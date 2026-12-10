// Polecenie `modularos` (dist/modularos.cjs, bundel MODULAROS_BUILD z esbuild.config.mjs). Odczyt: `guide`, `status`,
// `list [PAGE]`, `get KEY…`, `log`; zmiana: `set KEY=VALUE…`, `do ACTION`, `show SCREEN`; zgłoszenie do twórców:
// `report [--kind KIND] [TEXT]` (tekst jako jeden argument albo na stdin; wyjście nigdy go nie powtarza); znacznik kroku
// przewodnika: `mark STEP` (zamknięta lista, bez tekstu). Rozmawia wyłącznie
// z trasami `/api/agent/*` usługi na 127.0.0.1; każdą zmianę wykonuje aplikacja. `guide` jest statyczne: bez
// odczytu locka i bez połączenia. Złe użycie sprawdza `parseAgentChange` przed jakimkolwiek połączeniem.
// Polecenie nie ufa usłudze: każdą wartość z odpowiedzi sprawdza i maskuje po swojej stronie według listy operacji
// (`secret` zawsze `set` / `not set`, `personal` tylko w `get KEY`, wartości spoza listy jako `unknown`).
// Polecenie niczego nie uruchamia: ani aplikacji, ani usługi, ani agentów, ani innych programów.
import { findOp, MAX_PAIRS, needsAsk, OPS, parseAgentChange, parsePairs, valueAllowed } from "../agent-ops/ops";
import { cleanChecked, renderApplied, renderGet, renderGuide, renderList, renderLog, renderStatus } from "../agent-ops/render";
import {
  AGENT_EXIT, AGENT_REFUSALS, AGENT_ROUTES, exitForRefusal, GUIDE_STEPS, knownCause, REPORT_CODE_PATTERN, REPORT_KINDS, REPORT_TEXT_MAX,
  type AgentChangePair, type AgentChangeResult, type AgentLogEntry, type AgentOp, type AgentOpsList, type AgentRefusal,
  type AgentStateResponse,
} from "../agent-ops/wire";
// @ts-expect-error -- tekst przez loader `.md` (esbuild.config.mjs); tsc nie zna tego rozszerzenia.
import FACTS from "../../../shared/agent/facts.md";
import { send, ServiceDown, type Reply } from "./client";
import { discover } from "./discover";
import { cmdAsk, cmdPeople, type AskIo } from "./ask";
import { AFTER_APPLIED, AFTER_DONE, AFTER_SHOWN, AFTER_WAITING, M, PROBLEM_OTHER, PROBLEMS, said, type Say } from "./messages";

/** Limit zmiany: pytanie aplikacji trwa 120 s, kanał do aplikacji 135 s, polecenie czeka 140 s. */
export const CHANGE_TIMEOUT_MS = 140_000;
/** Limit odczytów i `show`. */
export const READ_TIMEOUT_MS = 15_000;
/** Po tylu ms bez odpowiedzi na zmianę z pytaniem polecenie pisze `asked:` (przycisk karty i tak jest czynny dopiero
 *  po 1000 ms, więc odpowiedź człowieka nie przychodzi wcześniej). */
export const ASKED_DELAY_MS = 1000;
/** Najwięcej kluczy w jednym `get`. */
export const MAX_GET_KEYS = 20;
/** Najwięcej wpisów `log`. */
const MAX_LOG = 100;

export interface Io {
  out: (s: string) => void;
  err: (s: string) => void;
  env: NodeJS.ProcessEnv;
  home?: string;
  healthTimeoutMs?: number;
  changeTimeoutMs?: number;
  readTimeoutMs?: number;
  askedDelayMs?: number;
  /** Tylko testy mutacji: `false` wyłącza sprawdzanie i maskowanie odpowiedzi usługi. */
  mask?: boolean;
  /** Tekst zgłoszenia ze stdin (domyślnie `process.stdin`, gdy nie jest terminalem). */
  stdin?: () => Promise<string>;
  /** Etap 4, `ask --wait`: Ctrl+C / zamknięcie terminala (brak = bez sygnałów), czas i limit oczekiwania (testy). */
  onSignal?: (fn: () => void) => () => void;
  now?: () => number;
  askWaitMs?: number;
}

/** Limit `report`: składanie, zgoda aplikacji i jedna próba wysyłki. */
export const REPORT_TIMEOUT_MS = 30_000;
/** Najwięcej bajtów czytanych ze stdin dla `report` (resztę polecenie odrzuca jako za długą). */
const STDIN_MAX = 64 * 1024;

/** Cały stdin procesu (najwyżej `STDIN_MAX` bajtów, najwyżej 5 s); terminal = pusty tekst (polecenie nie czeka na klawisze). */
function readProcessStdin(): Promise<string> {
  if (process.stdin.isTTY) return Promise.resolve("");
  return new Promise((resolve) => {
    const parts: Buffer[] = [];
    let size = 0;
    const done = () => { clearTimeout(timer); process.stdin.pause(); resolve(Buffer.concat(parts).toString("utf8")); };
    const timer = setTimeout(done, 5000);
    process.stdin.on("data", (c: Buffer) => { size += c.length; if (size <= STDIN_MAX) parts.push(c); else done(); });
    process.stdin.on("end", done);
    process.stdin.on("error", done);
  });
}

class Stop extends Error {
  constructor(readonly code: number, readonly say: Say) { super(say.sentence); }
}
const stop = (code: number, say: Say): never => { throw new Stop(code, say); };

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const CHANGE_RESULTS: ReadonlySet<string> = new Set(["applied", "declined", "timeout", "busy", "no-notch", "failed"]);
const AGENTS: ReadonlySet<string> = new Set(["claude", "codex", "terminal"]);
const ISO_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/;
/** Wersja aplikacji: liczby z kropkami i najwyżej jeden sufiks wydania (`-beta.4`, `-rc.1`, `-alpha`). */
const VERSION_RE = /^\d{1,4}(?:\.\d{1,4}){1,3}(?:-(?:alpha|beta|rc)(?:\.\d{1,4})?)?$/;
const BUILD_RE = /^\d{1,10}$/;

// ── Maskowanie po stronie polecenia ─────────────────────────────────────────────────────────

/** Wartość z usługi po sprawdzeniu: `secret` → `set` / `not set`; `personal` poza `get` → `set` / `not set`;
 *  wartość, której lista nie dopuszcza, → `unknown`. */
export function cleanValue(op: AgentOp | undefined, raw: unknown, explicitGet: boolean): string | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!op || typeof raw !== "string") return "unknown";
  if (op.kind === "do") return undefined;
  if (op.value === "secret") return raw === "not set" || raw === "" ? "not set" : "set";
  if (op.value === "personal" && !explicitGet) return raw === "" || raw === "not set" ? "not set" : "set";
  if (op.value === "personal" && raw === "") return "not set";
  return valueAllowed(op, raw) ? raw : "unknown";
}

function cleanValues(list: AgentOpsList, raw: unknown, keys: string[], explicitGet: boolean): Record<string, string> {
  const out: Record<string, string> = {};
  if (!isObj(raw)) return out;
  for (const k of keys) {
    const v = cleanValue(findOp(k, list), raw[k], explicitGet);
    if (v !== undefined) out[k] = v;
  }
  return out;
}

/** Problemy `status` z zamkniętej listy polecenia (messages.ts, PROBLEMS): id spoza listy → jedna pozycja `other`;
 *  zdanie `fix` zawsze polecenia, nigdy od usługi. */
export function cleanProblems(raw: unknown): AgentStateResponse["problems"] {
  if (!Array.isArray(raw)) return [];
  const out: AgentStateResponse["problems"] = [];
  let other = false;
  for (const p of raw.slice(0, 20)) {
    const id = isObj(p) && typeof p.id === "string" ? p.id : undefined;
    if (id !== undefined && Object.prototype.hasOwnProperty.call(PROBLEMS, id)) {
      if (!out.some((x) => x.id === id)) out.push({ id, fix: PROBLEMS[id] });
    } else other = true;
  }
  if (other) out.push({ ...PROBLEM_OTHER });
  return out;
}

function cleanState(body: Record<string, unknown>): AgentStateResponse {
  return {
    schema: 1,
    version: typeof body.version === "string" && VERSION_RE.test(body.version) ? body.version : "unknown",
    build: typeof body.build === "string" && BUILD_RE.test(body.build) ? body.build
      : typeof body.build === "number" && Number.isInteger(body.build) && body.build >= 0 ? String(body.build) : "unknown",
    switch: body.switch === true,
    values: {},
    problems: cleanProblems(body.problems),
  };
}

/** Wpisy dziennika z usługi po sprawdzeniu; wartość `personal` i `secret` tylko jako `set` / `not set`. */
export function cleanLog(list: AgentOpsList, raw: unknown): AgentLogEntry[] {
  if (!Array.isArray(raw)) return [];
  return raw.slice(-MAX_LOG).flatMap((e) => {
    if (!isObj(e) || typeof e.at !== "string" || !ISO_RE.test(e.at) || typeof e.agent !== "string" || !AGENTS.has(e.agent)) return [];
    if (typeof e.result !== "string" || !CHANGE_RESULTS.has(e.result) || typeof e.key !== "string") return [];
    const op = findOp(e.key, list);
    if (!op) return [];
    // Zgłoszenie agenta (`about.report`): sam numer `MO-…`, nic innego.
    const value = op.key === "about.report" ? (typeof e.value === "string" && REPORT_CODE_PATTERN.test(e.value) ? e.value : "")
      : op.kind === "do" ? "" : cleanValue(op, e.value, false) ?? "unknown";
    const cause = e.result === "failed" ? knownCause(e.cause) : undefined;
    return [{ at: e.at, agent: e.agent as AgentLogEntry["agent"], key: op.key, value, result: e.result as AgentChangeResult, ...(cause ? { cause } : {}) }];
  });
}

const UNDO_PREFIX = "modularos set ";

/** Poprzednia wartość z pola `undo` jednego wyniku. Aplikacja i usługa niosą pełne polecenie
 *  `modularos set <klucz>=<wartość>` dla klucza tego wyniku; sama wartość też jest przyjmowana. Inny klucz, drugi
 *  argument albo cokolwiek dopisane do polecenia = brak wartości (a więc brak linii `undo:`). */
export function undoValue(key: string, undo: string): string {
  if (!undo.startsWith(UNDO_PREFIX)) return undo;
  const rest = undo.slice(UNDO_PREFIX.length);
  if (!rest.startsWith(`${key}=`)) return "";
  const value = rest.slice(key.length + 1);
  return /[\s\u0000-\u001f\u007f`$;|&<>()\\'"]/.test(value) ? "" : value;
}

/** Poprzednie wartości dla linii `undo:`: tylko `plain`, tylko dozwolone przez listę, tylko dla wysłanych kluczy. */
export function cleanUndo(list: AgentOpsList, changes: AgentChangePair[], results: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (!Array.isArray(results)) return out;
  for (const r of results) {
    if (!isObj(r) || typeof r.key !== "string" || typeof r.undo !== "string") continue;
    const c = changes.find((x) => x.key === r.key);
    const op = findOp(r.key, list);
    if (!c || !op || op.kind !== "set" || (op.value ?? "plain") !== "plain") continue;
    const prev = undoValue(op.key, r.undo);
    if (!valueAllowed(op, prev)) continue;
    out[c.key] = prev;
  }
  return out;
}

// Bez maskowania (wyłącznie testy mutacji): surowe wartości z usługi.
function rawValues(raw: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (isObj(raw)) for (const [k, v] of Object.entries(raw)) if (typeof v === "string") out[k] = v;
  return out;
}

// ── Rozmowa z usługą ────────────────────────────────────────────────────────────────────────

/** Polecenie szuka usługi poza domyślnym katalogiem albo portem. */
export function otherLocation(env: NodeJS.ProcessEnv): boolean {
  return !!(env.MC_DOCK_DIR || env.MC_DOCK_PORT);
}

async function port(io: Io): Promise<number> {
  const d = await discover(io.env, { home: io.home, healthTimeoutMs: io.healthTimeoutMs });
  switch (d.state) {
    case "up": return d.port;
    case "down": return stop(AGENT_EXIT.unavailable, M.notRunning());
    case "foreign": return stop(AGENT_EXIT.unavailable, M.foreign());
    case "sandboxed": return stop(AGENT_EXIT.unavailable, M.sandboxed());
    default: return stop(AGENT_EXIT.unavailable, M.starting());
  }
}

/** Jedno żądanie do usługi. `onWaiting` (linia `asked:`) biegnie dopiero po odnalezieniu usługi i tylko wtedy, gdy
 *  odpowiedź nie przyszła w `askedDelayMs`: odmowa werdyktu albo wynik bez pytania (busy, no-notch) przychodzą od razu,
 *  więc nie zostawiają na stdout zdania o pytaniu, którego nikt nie pokazał. */
async function call(io: Io, method: "GET" | "POST", path: string, body: unknown, timeoutMs: number,
  opts: { onTimeout?: () => never; onWaiting?: () => void; refusal?: (r: AgentRefusal, b: Record<string, unknown>) => Say | null } = {}): Promise<Record<string, unknown>> {
  const p = await port(io);
  const waiting = opts.onWaiting ? setTimeout(opts.onWaiting, io.askedDelayMs ?? ASKED_DELAY_MS) : undefined;
  let reply: Reply;
  try {
    reply = await send(p, method, path, body, timeoutMs);
  } catch (e) {
    if (e instanceof ServiceDown && e.code === "timeout" && opts.onTimeout) return opts.onTimeout();
    return stop(AGENT_EXIT.unavailable, M.starting());
  } finally {
    clearTimeout(waiting);
  }
  const b = reply.body;
  if (b.ok === false) {
    const r = typeof b.error === "string" && (AGENT_REFUSALS as readonly string[]).includes(b.error) ? b.error as AgentRefusal : null;
    // Odmowa spoza listy klas (np. `not-found` usługi bez tras `/api/agent/*`): usługa w innej wersji niż polecenie.
    if (!r) return stop(AGENT_EXIT.unavailable, M.needsRestart());
    if (r === "no-notch") return stop(AGENT_EXIT.refused, M.noNotch(OPS, findOp("notch.widget")));
    const own = opts.refusal?.(r, b);
    if (own) return stop(exitForRefusal(r), own);
    return stop(exitForRefusal(r), M.refusal(r));
  }
  if (reply.status === 404) return stop(AGENT_EXIT.unavailable, M.needsRestart());
  if (reply.status !== 200) return stop(AGENT_EXIT.other, M.unexpected());
  return b;
}

function stateQuery(keys: string[]): string {
  return `${AGENT_ROUTES.state}?${new URLSearchParams({ keys: keys.join(",") }).toString()}`;
}

// ── Podpolecenia ────────────────────────────────────────────────────────────────────────────

async function cmdStatus(io: Io): Promise<number> {
  if (otherLocation(io.env)) io.err(M.otherLocation() + "\n");
  const b = await call(io, "GET", stateQuery([]), undefined, io.readTimeoutMs ?? READ_TIMEOUT_MS);
  const state: AgentStateResponse = io.mask === false
    ? { schema: 1, version: String(b.version), build: String(b.build), switch: b.switch === true, values: {}, problems: (b.problems as AgentStateResponse["problems"]) ?? [] }
    : cleanState(b);
  io.out(renderStatus(state));
  return AGENT_EXIT.done;
}

async function cmdList(io: Io, args: string[]): Promise<number> {
  if (args.length > 1) return stop(AGENT_EXIT.usage, M.usage());
  const page = args[0];
  if (page !== undefined && !OPS.pages.some((p) => p.id === page)) return stop(AGENT_EXIT.usage, M.unknownPage(page));
  const keys = OPS.operations.filter((o) => (page === undefined || o.page === page) && o.kind !== "do").map((o) => o.key);
  const b = await call(io, "GET", stateQuery(keys), undefined, io.readTimeoutMs ?? READ_TIMEOUT_MS);
  const values = io.mask === false ? rawValues(b.values) : cleanValues(OPS, b.values, keys, false);
  io.out(renderList(OPS, values, page));
  return AGENT_EXIT.done;
}

async function cmdGet(io: Io, keys: string[]): Promise<number> {
  if (!keys.length) return stop(AGENT_EXIT.usage, M.needKeys());
  if (keys.length > MAX_GET_KEYS) return stop(AGENT_EXIT.usage, M.tooManyKeys(MAX_GET_KEYS));
  for (const k of keys) if (!findOp(k)) return stop(AGENT_EXIT.usage, M.unknownKey(k));
  const uniq = [...new Set(keys)];
  const read = uniq.filter((k) => findOp(k)?.kind !== "do");
  const b = read.length ? await call(io, "GET", stateQuery(read), undefined, io.readTimeoutMs ?? READ_TIMEOUT_MS) : {};
  const values = io.mask === false ? rawValues(b.values) : cleanValues(OPS, b.values, read, true);
  const checked = cleanChecked(b.checked, read);
  io.out(renderGet(OPS, values, uniq, checked));
  // Wartość z wcześniejszego sprawdzenia: agent czyta ją jeszcze raz, zamiast brać ją za bieżącą.
  for (const k of read) if (checked[k] === "earlier" && values[k] !== undefined) io.err(`next: ${M.checkAgain(k)}\n`);
  // Coś czeka na człowieka: jeden krok dla niego (bez wartości, imion i kodów).
  for (const k of read) if (values[k] === "waiting" && AFTER_WAITING[k]) io.err(`next: ${AFTER_WAITING[k]}\n`);
  return AGENT_EXIT.done;
}

async function cmdLog(io: Io, args: string[]): Promise<number> {
  if (args.length) return stop(AGENT_EXIT.usage, M.usage());
  const b = await call(io, "GET", AGENT_ROUTES.log, undefined, io.readTimeoutMs ?? READ_TIMEOUT_MS);
  const entries = io.mask === false ? (Array.isArray(b.entries) ? b.entries as AgentLogEntry[] : []) : cleanLog(OPS, b.entries);
  io.out(renderLog(OPS, entries));
  return AGENT_EXIT.done;
}

/** Błąd `parseAgentChange` → zdanie dla agenta (kod 2). */
function changeUsage(error: string, key: string | undefined, pairs: AgentChangePair[]): Say {
  const op = key !== undefined ? findOp(key) : undefined;
  switch (error) {
    case "bad-key":
      if (!op) return key !== undefined && pairs.filter((p) => p.key === key).length > 1 ? M.pairCount(MAX_PAIRS) : M.unknownKey(key);
      if (op.kind === "do") return M.isAction(op.key);
      if (op.class === "person-only" && op.show) return M.personOnly(op.key, op.show);
      if (op.class === "secret") return M.secret(OPS, op);
      return M.readOnly(OPS, op);
    case "bad-value": return op ? M.badValue(op) : M.pairCount(MAX_PAIRS);
    case "agent-value": return M.agentValue(OPS, op);
    default: {
      const ask = pairs.find((p) => { const o = findOp(p.key); return !!o && needsAsk(o, p.value); });
      const askOp = ask ? findOp(ask.key) : undefined;
      return M.oneExposes(ask?.key, askOp?.type === "enum" ? ask?.value : undefined);
    }
  }
}

/** Wynik `POST /api/agent/change` (nie odmowa). */
function changeResult(body: Record<string, unknown>): AgentChangeResult {
  return typeof body.result === "string" && CHANGE_RESULTS.has(body.result) ? body.result as AgentChangeResult : stop(AGENT_EXIT.other, M.unexpected());
}

function resultExit(r: AgentChangeResult, body: Record<string, unknown> = {}, op?: AgentOp): number {
  switch (r) {
    case "timeout": return stop(AGENT_EXIT.noAnswer, M.timeout());
    case "declined": return stop(AGENT_EXIT.declined, M.declined());
    case "busy": return stop(AGENT_EXIT.refused, M.busy());
    case "no-notch": return stop(AGENT_EXIT.refused, M.noNotch(OPS, findOp("notch.widget")));
    case "failed": {
      const cause = knownCause(body.cause);
      return stop(AGENT_EXIT.other, cause ? M.failedBecause(cause, OPS, op) : M.failed());
    }
    default: return AGENT_EXIT.done;
  }
}

async function cmdSet(io: Io, args: string[]): Promise<number> {
  const pairs = parsePairs(args);
  if (!pairs || !pairs.length) return stop(AGENT_EXIT.usage, pairs ? M.pairCount(MAX_PAIRS) : M.badPairs());
  // Wołający może być agentem: wartości spoza `agentValues` polecenie odrzuca samo, niezależnie od usługi.
  const v = parseAgentChange(pairs, { agent: true });
  if (!v.ok) return stop(AGENT_EXIT.usage, changeUsage(v.error, v.key, pairs));
  const b = await call(io, "POST", AGENT_ROUTES.change, { changes: v.changes }, io.changeTimeoutMs ?? CHANGE_TIMEOUT_MS, {
    onTimeout: () => stop(AGENT_EXIT.noAnswer, M.noReply()),
    onWaiting: v.ask ? () => io.out(M.asked() + "\n") : undefined,
  });
  const r = changeResult(b);
  if (r !== "applied") return resultExit(r, b, v.changes.length === 1 ? findOp(v.changes[0].key) : undefined);
  const before = io.mask === false ? rawUndo(b.results) : cleanUndo(OPS, v.changes, b.results);
  io.out(renderApplied(OPS, v.changes, before));
  const after = v.changes.map((c) => AFTER_APPLIED[`${c.key}=${c.value}`]).filter(Boolean);
  for (const n of after) io.err(`next: ${n}\n`);
  return AGENT_EXIT.done;
}

function rawUndo(results: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (Array.isArray(results)) for (const r of results) if (isObj(r) && typeof r.key === "string" && typeof r.undo === "string") out[r.key] = r.undo;
  return out;
}

/** Wartość, z jaką `do ACTION` idzie do usługi (para `{key: ACTION, value: "run"}` w `POST /api/agent/change`). */
export const DO_VALUE = "run";

async function cmdDo(io: Io, args: string[]): Promise<number> {
  if (args.length !== 1) return stop(AGENT_EXIT.usage, M.usage());
  const op = findOp(args[0]);
  if (!op) return stop(AGENT_EXIT.usage, M.unknownAction(args[0]));
  if (op.kind !== "do") return stop(AGENT_EXIT.usage, op.kind === "set" ? M.notAction(op.key) : changeUsage("bad-key", op.key, []));
  const b = await call(io, "POST", AGENT_ROUTES.change, { changes: [{ key: op.key, value: DO_VALUE }] }, io.changeTimeoutMs ?? CHANGE_TIMEOUT_MS, {
    onTimeout: () => stop(AGENT_EXIT.noAnswer, M.noReply()),
    onWaiting: op.class === "exposes" ? () => io.out(M.asked() + "\n") : undefined,
  });
  const r = changeResult(b);
  if (r !== "applied") return resultExit(r, b, op);
  io.out(`applied: ${op.key}\n`);
  const after = AFTER_DONE[op.key];
  if (after) io.err(`next: ${after}\n`);
  return AGENT_EXIT.done;
}

async function cmdShow(io: Io, args: string[]): Promise<number> {
  // Ścieżki od wołającego nie ma: folder dla `add-folder` wybiera człowiek w oknie systemu.
  if (args.length > 1 && args[0] === "add-folder") return stop(AGENT_EXIT.usage, M.addFolderTakesNoPath());
  if (args.length !== 1) return stop(AGENT_EXIT.usage, M.usage());
  const screen = OPS.screens.find((s) => s.id === args[0]);
  if (!screen) return stop(AGENT_EXIT.usage, M.unknownScreen(args[0]));
  const b = await call(io, "POST", AGENT_ROUTES.show, { screen: screen.id }, io.readTimeoutMs ?? READ_TIMEOUT_MS, {
    // `cooling-down` przy `show`: limit usługi (znacznik `limit`) albo okno otwarte przed chwilą (aplikacja, ekran dawnych
    // promptów). Żadne z nich nie jest kliknięciem „Not now”.
    refusal: (r, body) => r !== "cooling-down" ? null
      : body.limit === "per-minute" ? M.showPerMinute()
      : screen.id === "past-prompts" ? M.pastPromptsOpenedRecently() : null,
  });
  switch (b.result) {
    case "shown": {
      io.out(`shown: ${screen.id}\n`);
      const after = AFTER_SHOWN[screen.id];
      if (after) io.err(`next: ${after}\n`);
      return AGENT_EXIT.done;
    }
    // Ekran dawnych promptów odmawia bez powodu wyłącznie po „Not now” człowieka (limit 10 minut niesie `cooling-down`):
    // to decyzja człowieka (kod 5), nie błąd.
    case "declined":
      return screen.id === "past-prompts" ? stop(AGENT_EXIT.declined, M.pastPromptsNotNow()) : stop(AGENT_EXIT.refused, M.showDeclined());
    case "failed": return stop(AGENT_EXIT.other, M.failed());
    default: return stop(AGENT_EXIT.other, M.unexpected());
  }
}

/** `report [--kind problem|idea|setup-note] [TEXT]`: zgłoszenie do twórców. Wyjście: numer i liczba zamaskowanych
 *  miejsc; tekst nigdy nie wraca na stdout ani stderr. */
async function cmdReport(io: Io, args: string[]): Promise<number> {
  let kind = "problem";
  const rest: string[] = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === "--kind") { kind = args[++i] ?? ""; continue; }
    if (a.startsWith("--kind=")) { kind = a.slice("--kind=".length); continue; }
    rest.push(a);
  }
  if (!(REPORT_KINDS as readonly string[]).includes(kind) || rest.length > 1) return stop(AGENT_EXIT.usage, M.reportUsage());
  const text = rest.length === 1 ? rest[0] : await (io.stdin ?? readProcessStdin)();
  if (!text.trim()) return stop(AGENT_EXIT.usage, M.reportEmpty());
  if ([...text].length > REPORT_TEXT_MAX) return stop(AGENT_EXIT.usage, M.reportTooLong(REPORT_TEXT_MAX));
  const b = await call(io, "POST", AGENT_ROUTES.report, { kind, text }, io.changeTimeoutMs ?? REPORT_TIMEOUT_MS, {
    onTimeout: () => stop(AGENT_EXIT.noAnswer, M.noReply()),
  });
  const code = typeof b.code === "string" && REPORT_CODE_PATTERN.test(b.code) ? b.code : null;
  const masked = typeof b.masked === "number" && Number.isInteger(b.masked) && b.masked >= 0 && b.masked < 10_000 ? b.masked : 0;
  if ((b.result !== "sent" && b.result !== "queued") || !code) return stop(AGENT_EXIT.other, M.reportNotSent());
  io.out(`${b.result === "sent" ? "sent" : "saved"}: ${code}\nmasked: ${masked}\n`);
  io.err(`next: tell the person the report number ${code}${b.result === "queued" ? "; it goes out when this Mac is online" : ""}.\n`);
  return AGENT_EXIT.done;
}

/** `mark STEP`: znacznik kroku przewodnika z zamkniętej listy (nieznany krok = złe użycie, bez połączenia). */
async function cmdMark(io: Io, args: string[]): Promise<number> {
  if (args.length !== 1) return stop(AGENT_EXIT.usage, M.usage());
  if (!(GUIDE_STEPS as readonly string[]).includes(args[0])) return stop(AGENT_EXIT.usage, M.unknownStep(args[0]));
  const b = await call(io, "POST", AGENT_ROUTES.mark, { step: args[0] }, io.readTimeoutMs ?? READ_TIMEOUT_MS);
  if (b.result !== "marked") return stop(AGENT_EXIT.other, M.unexpected());
  io.out(`marked: ${args[0]}\n`);
  return AGENT_EXIT.done;
}

/** Etap 4: `people` i `ask` (ask.ts) z rozmową z usługą tego pliku. */
function askIo(io: Io): AskIo {
  return {
    out: io.out, err: io.err, stdin: io.stdin ?? readProcessStdin,
    call: (method, path, body, timeoutMs) => call(io, method, path, body, timeoutMs, {
      onTimeout: () => stop(AGENT_EXIT.noAnswer, { sentence: "modularOS did not answer in time.", next: "run modularos ask --wait again." }),
    }),
    stop, ...(io.now ? { now: io.now } : {}), ...(io.onSignal ? { onSignal: io.onSignal } : {}),
    ...(io.askWaitMs !== undefined ? { waitTotalMs: io.askWaitMs } : {}),
  };
}

export async function run(argv: string[], io: Io): Promise<number> {
  const [cmd, ...args] = argv;
  try {
    switch (cmd) {
      case "guide":
        if (args.length) return stop(AGENT_EXIT.usage, M.usage());
        io.out(renderGuide(OPS, FACTS as string));
        return AGENT_EXIT.done;
      case "status":
        if (args.length) return stop(AGENT_EXIT.usage, M.usage());
        return await cmdStatus(io);
      case "list": return await cmdList(io, args);
      case "get": return await cmdGet(io, args);
      case "log": return await cmdLog(io, args);
      case "set": return await cmdSet(io, args);
      case "do": return await cmdDo(io, args);
      case "show": return await cmdShow(io, args);
      case "report": return await cmdReport(io, args);
      case "mark": return await cmdMark(io, args);
      case "people": return await cmdPeople(askIo(io), args);
      case "ask": return await cmdAsk(askIo(io), args);
      case undefined: return stop(AGENT_EXIT.usage, M.usage());
      default: return stop(AGENT_EXIT.usage, M.unknownCommand(cmd));
    }
  } catch (e) {
    if (e instanceof Stop) { io.err(said(e.say)); return e.code; }
    io.err(said(M.unexpected()));
    return AGENT_EXIT.other;
  }
}

// Bundel testu (scripts/test.mjs: `<n>-main.test.cjs`) importuje `run` i też jest modułem głównym: wtedy bez startu.
if (require.main === module && !/\.test\.cjs$/.test(__filename)) {
  void run(process.argv.slice(2), {
    out: (s) => process.stdout.write(s), err: (s) => process.stderr.write(s), env: process.env,
    // `ask --wait`: Ctrl+C, zamknięcie terminala albo koniec narzędzia Bash przerywają czekanie (bez tego proces ginie).
    onSignal: (fn) => {
      const h = () => fn();
      for (const s of ["SIGINT", "SIGTERM", "SIGHUP"] as const) process.on(s, h);
      return () => { for (const s of ["SIGINT", "SIGTERM", "SIGHUP"] as const) process.off(s, h); };
    },
  }).then((code) => {
    process.exitCode = code;
    // Po przerwaniu długie czekanie usługi jeszcze trwa: koniec po wypisaniu wyjścia, bez czekania na nie.
    if (code === 130) process.stdout.write("", () => process.exit(code));
  });
}
