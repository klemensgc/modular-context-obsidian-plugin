/** Human decisions for live Claude Code command hooks. No terminal keystrokes,
 * permission-mode changes, stored approvals, or approval-on-timeout.
 *
 * S0 (decyzje przez demona i w terminalu): mostek obsługuje WYŁĄCZNIE PermissionRequest —
 * także dla AskUserQuestion i ExitPlanMode. Trzymany PermissionRequest nie ukrywa okna
 * w terminalu (Claude Code 2.1.303 pokazuje je równolegle), więc pierwsza odpowiedź wygrywa:
 * z tablicy (respond) albo z terminala (wtedy łącznik zdarzeń woła settle(…, "terminal" | "gone")).
 * Jak długo trzymać (widz albo dowód okna w terminalu), rozstrzyga hook-intake.
 * PreToolUse nigdy tu nie trafia — trzymany ukrywał pytanie/plan w terminalu.
 *
 * Decyzje hostowane (`hosted`, spec D1 §5.5, K0-18): pytania zadań `claude -p` z kanału stdio
 * (`control_request can_use_tool`), rejestrowane przez HookIntake.decideHosted. Terminala nie mają,
 * więc nie dotyczą ich heurystyki „odpowiedziano w terminalu” (nowe okno narzędzia-dialogu tej
 * sesji nie zamyka hostowanej karty, a nowa hostowana karta nie zamyka cudzych). Limit podaje
 * zgłaszający (`timeoutMs`, zadania: 30 min) i obowiązuje on zarówno w timerze, jak i w respond(). */
import { createHash, randomUUID } from "node:crypto";
import type { DockAgent } from "./dock-server";

export interface DockQuestion {
  question: string;
  header?: string;
  multiSelect?: boolean;
  options: { label: string; description?: string }[];
}

export interface DockRequest {
  id: string;
  type: "question" | "permission" | "plan";
  via: "hook";
  tool: string;
  summary: string;
  questions?: DockQuestion[];
  diff?: { file: string; preview: string; added: number; removed: number };
  plan?: string;
  /** Opis słowami, który Claude Code dołącza do wywołania narzędzia (`tool_input.description`, np. Bash) — widget
   * pokazuje go w zwiniętej linii zgody zamiast surowej komendy (WIDGET-R4). Brak = brak pola. */
  description?: string;
}

interface HookInput {
  bridge_request_id: string;
  bridge_sent_at: number;
  hook_event_name: "PermissionRequest";
  session_id: string;
  tool_name: string;
  tool_input: Record<string, unknown>;
  tool_use_id?: string;
  agent_id?: string;
  cwd?: string;
}

interface Pending {
  input: HookInput;
  request: DockRequest;
  createdAt: number;
  /** Limit tego żądania (ms) — zapisany przy enqueue, używany w timerze i w respond(). */
  timeoutMs: number;
  /** Decyzja hostowana (kanał stdio zadania): poza heurystykami zamknięcia w terminalu. */
  hosted: boolean;
  timer: ReturnType<typeof setTimeout>;
  finish: (output: object, how: SettleHow) => void;
}

/** `code` = klasa błędu dla zgłaszającego bez parsowania treści (np. `plan-missing`, spec D1-32). */
export class BridgeError extends Error {
  constructor(readonly status: number, message: string, readonly code?: string) { super(message); }
}

/** Opcje pojedynczego żądania. `timeoutMs` podany jawnie jest przycinany do
 *  [REQUEST_TIMEOUT_MIN_MS, REQUEST_TIMEOUT_MAX_MS]; bez niego obowiązuje limit instancji. */
export interface EnqueueOptions {
  timeoutMs?: number;
  hosted?: boolean;
}

/** Jak zamknięto oczekujący hook:
 *  board = odpowiedź z tablicy (respond);
 *  terminal = człowiek odpowiedział w terminalu agenta — dowód wprost: PostToolUse/PostToolUseFailure
 *    tego wywołania albo nowe okno tego samego dialogu (kolejny plan/pytanie tej sesji i agenta);
 *  disconnect = Claude zerwał połączenie hooka — zwykle odmowa w terminalu (Esc), ale też zabity
 *    proces, zamknięty terminal, przerwana tura: NIE jest dowodem odpowiedzi człowieka;
 *  gone = okna już nie ma, ale nie wiadomo, kto je zamknął: prompt, Stop, StopFailure, SubagentStop,
 *    koniec sesji/procesu, nowy start sesji;
 *  unattended = nikt nie patrzył na tablicę, a terminal nie potwierdził okna (claude -p, subagent
 *    w tle) — szybkie `{}` jak przed S0, zamiast 10 min czekania agenta bez okna;
 *  moved-on = ten sam agent tej sesji uruchomił później narzędzie, którego Claude Code nie wykonuje
 *    równolegle z czekającym (hook-intake: `movedOnEvidence`) — okna zgody już nie ma; kto i jak je
 *    zamknął (np. wbudowana kontrola bezpieczeństwa Claude Code), nie wiadomo;
 *  timeout = limit hooka, released = jawne zwolnienie (release), closed = zamknięcie mostka.
 *  Wszystko poza `board` kończy hook odpowiedzią `{}` (brak decyzji — nigdy zgoda ani odmowa). */
export type SettleHow = "board" | "terminal" | "timeout" | "disconnect" | "gone" | "moved-on" | "unattended" | "released" | "closed";

/** Hak rozstrzygnięcia (kontrakt nadzorcy §4): kolejka propozycji przestawia powiązane
 *  propozycje na `stale`, gdy decyzja zamknęła się gdzie indziej. Bez treści odpowiedzi. */
export interface SettledInfo {
  requestId: string;
  sessionId: string;
  type: DockRequest["type"];
  tool: string;
  how: SettleHow;
  at: number;
}
export type SettledListener = (info: SettledInfo) => void;
/** Odpowiedź człowieka w terminalu agenta — tylko dowód wprost (`terminal`). */
export const inTerminal = (how: SettleHow): boolean => how === "terminal";
/** Okno zamknięte po stronie terminala: odpowiedź (`terminal`) albo zerwany hook (`disconnect`). */
export const closedInTerminal = (how: SettleHow): boolean => how === "terminal" || how === "disconnect";
/** Narzędzia-dialogi: jedno okno na raz — nowe żądanie tej sesji i agenta dowodzi, że poprzednie
 *  okno tego narzędzia zostało w terminalu zamknięte (np. „keep planning” → nowy plan). */
const DIALOG_TOOLS = new Set(["AskUserQuestion", "ExitPlanMode"]);

const SID = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;
const NONCE = /^[a-zA-Z0-9_-]{16,128}$/;
const MAX_PENDING = 64;
const MAX_TEXT = 256_000;
const MAX_RECENT = 4096;
const REPLAY_TTL = 60 * 60_000;
export const HOOK_TIMEOUT_MS = 10 * 60_000;
/** Zakres limitu podawanego per żądanie (spec D1 §5.5 pkt 3): 60 s … 2 h. */
export const REQUEST_TIMEOUT_MIN_MS = 60_000;
export const REQUEST_TIMEOUT_MAX_MS = 2 * 60 * 60_000;
/** Ile pamiętamy sposób zamknięcia (409 „answered in terminal”, znacznik dla strony). */
const SETTLED_TTL = 10 * 60_000;
const MAX_SETTLED = 512;
/** Okno, w którym /api/agents zgłasza stronie zamknięcia w terminalu. */
export const SETTLED_REPORT_MS = 30_000;
/** Pytanie oddane bez odpowiedzi, którego okno w terminalu agenta nadal stoi (`TerminalAsk`). */
const TERMINAL_ASK_HOWS: ReadonlySet<SettleHow> = new Set(["unattended", "timeout"]);
export const TERMINAL_ASK_TTL_MS = 60 * 60_000;
const MAX_TERMINAL_ASKS = 64;

/** Pytanie AskUserQuestion, które mostek oddał hookowi bez odpowiedzi (`unattended`, `timeout`): Claude Code pokazuje
 *  je dalej w terminalu agenta, ale odpowiedź z tablicy już do niego nie trafi. Zostaje wyłącznie w pamięci demona, do
 *  przeczytania na karcie z odesłaniem do terminala; nie ma requestId, więc nic nie da się na nie wysłać. Znika przy
 *  nowej decyzji tej sesji, odpowiedzi w terminalu, nowym poleceniu, końcu tury albo sesji (`forgetTerminalAsk`). */
export interface TerminalAsk {
  sessionId: string;
  agentId: string | null;
  questions: DockQuestion[];
  at: number;
  /** `askKey` decyzji, z której pytanie zostało (to samo okno = ten sam klucz w `asks` przed oddaniem i po nim). */
  key: string;
}

/** Nieprzezroczysty klucz okna decyzji dla `asks` w GET /api/agents: stały dla jednego okna (także gdy mostek odda hook,
 *  a pytanie stoi dalej w terminalu), inny dla każdego następnego. Z klucza nie da się odtworzyć requestId, więc nie
 *  służy do odpowiedzi. */
export function askKey(requestId: string): string {
  return "k" + createHash("sha256").update(`ask|${requestId}`).digest("hex").slice(0, 20);
}

function object(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value);
}
function text(value: unknown, max = MAX_TEXT): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= max;
}

function validateInput(raw: unknown, now: number): HookInput {
  if (!object(raw) || !text(raw.session_id, 128) || !SID.test(raw.session_id)
    || !text(raw.bridge_request_id, 128) || !NONCE.test(raw.bridge_request_id)
    || typeof raw.bridge_sent_at !== "number" || !Number.isFinite(raw.bridge_sent_at)
    || Math.abs(now - raw.bridge_sent_at) > 30_000
    || !text(raw.tool_name, 160) || !object(raw.tool_input)
    || raw.hook_event_name !== "PermissionRequest") {
    throw new BridgeError(400, "invalid or expired hook request");
  }
  if (raw.cwd !== undefined && !text(raw.cwd, 8192)) throw new BridgeError(400, "invalid working directory");
  if (raw.tool_use_id !== undefined && !text(raw.tool_use_id, 256)) throw new BridgeError(400, "invalid tool use id");
  if (raw.agent_id !== undefined && !text(raw.agent_id, 256)) throw new BridgeError(400, "invalid subagent id");
  return raw as unknown as HookInput;
}

function questions(input: Record<string, unknown>): DockQuestion[] {
  const qs = input.questions;
  if (!Array.isArray(qs) || qs.length < 1 || qs.length > 4) throw new BridgeError(400, "invalid questions");
  const seen = new Set<string>();
  return qs.map((q) => {
    if (!object(q) || !text(q.question, 8192) || seen.has(q.question)
      || !Array.isArray(q.options) || q.options.length < 1 || q.options.length > 12
      || (q.multiSelect !== undefined && typeof q.multiSelect !== "boolean")
      || (q.header !== undefined && !text(q.header, 512))) throw new BridgeError(400, "invalid question");
    seen.add(q.question);
    const options = q.options.map((o) => {
      if (!object(o) || !text(o.label, 2048)
        || (o.description !== undefined && typeof o.description !== "string")) throw new BridgeError(400, "invalid option");
      return { label: o.label, ...(typeof o.description === "string" ? { description: o.description } : {}) };
    });
    return { question: q.question, options, multiSelect: q.multiSelect === true,
      ...(typeof q.header === "string" ? { header: q.header } : {}) };
  });
}

function makeRequest(input: HookInput): DockRequest {
  const ti = input.tool_input;
  const type = input.tool_name === "AskUserQuestion" ? "question"
    : input.tool_name === "ExitPlanMode" ? "plan" : "permission";
  const request: DockRequest = { id: randomUUID(), type, via: "hook", tool: input.tool_name,
    summary: typeof ti.description === "string" && ti.description ? ti.description
      : typeof ti.command === "string" ? ti.command
      : typeof ti.file_path === "string" ? `${input.tool_name}: ${ti.file_path}`
      : `${input.tool_name}: ${JSON.stringify(ti)}` };
  if (typeof ti.description === "string" && ti.description.trim()) request.description = ti.description.trim().slice(0, 300);
  if (type === "question") {
    request.questions = questions(ti);
    request.summary = request.questions.map((q) => q.question).join(" · ");
  }
  if (type === "plan") {
    // The official hook payload contains the injected plan and planFilePath.
    // Never read a guessed plan path or approve an undisplayed plan.
    if (!text(ti.plan)) throw new BridgeError(400, "plan content unavailable; use Claude's terminal", "plan-missing");
    request.plan = ti.plan;
    request.summary = "Plan czeka na zatwierdzenie";
  }
  if (input.tool_name === "Edit" && typeof ti.file_path === "string"
    && typeof ti.old_string === "string" && typeof ti.new_string === "string") {
    const oldLines = ti.old_string ? ti.old_string.split("\n") : [];
    const newLines = ti.new_string ? ti.new_string.split("\n") : [];
    request.summary = `Edit: ${ti.file_path}${ti.replace_all === true ? " · wszystkie wystąpienia" : " · jedno wystąpienie"}`;
    request.diff = { file: ti.file_path,
      preview: [...oldLines.map((l) => `-${l}`), ...newLines.map((l) => `+${l}`)].join("\n"),
      added: newLines.length, removed: oldLines.length };
  }
  // Commands and tool inputs stay complete: approval must identify the entire operation.
  if (type === "permission" && typeof ti.command === "string") request.summary = ti.command;
  else if (type === "permission" && !request.diff) request.summary = `${input.tool_name}\n${JSON.stringify(ti, null, 2)}`;
  return request;
}

/** In-memory pending queue. A disconnected hook is removed immediately. */
export class ControlBridge {
  private pending = new Map<string, Pending>();
  private recent = new Map<string, number>();
  /** requestId → jak i kiedy zamknięty (bez treści), ograniczone czasem i liczbą. */
  private closedLog = new Map<string, SettledInfo>();
  private listeners = new Set<SettledListener>();
  /** sessionId → pytanie oddane bez odpowiedzi, wciąż otwarte w terminalu (najstarsze wypadają). */
  private terminalAsks = new Map<string, TerminalAsk>();
  private stopped = false;
  constructor(private readonly timeoutMs = HOOK_TIMEOUT_MS, private readonly now = Date.now) {}

  get size(): number { return this.pending.size; }
  /** Subskrypcja zamknięć (hak onSettled). Zwraca odpięcie. Wyjątek słuchacza nie psuje settle. */
  onSettled(listener: SettledListener): () => void {
    this.listeners.add(listener);
    return () => { this.listeners.delete(listener); };
  }
  /** Sposób zamknięcia znanego requestId (≤10 min), null = nieznany albo nadal otwarty. */
  settledHow(requestId: string): SettleHow | null {
    return this.closedLog.get(requestId)?.how ?? null;
  }
  /** Zamknięcia po stronie terminala z ostatnich `withinMs`: `terminal` → strona pokazuje
   *  „Answered in terminal”, `disconnect` → „Closed in terminal” (Esc albo koniec procesu —
   *  nie twierdzimy, że człowiek odpowiedział). */
  recentTerminal(withinMs = SETTLED_REPORT_MS): { requestId: string; sessionId: string; at: number; how: "terminal" | "disconnect" }[] {
    const now = this.now();
    const out: { requestId: string; sessionId: string; at: number; how: "terminal" | "disconnect" }[] = [];
    for (const s of this.closedLog.values()) {
      if ((s.how === "terminal" || s.how === "disconnect") && now - s.at <= withinMs) {
        out.push({ requestId: s.requestId, sessionId: s.sessionId, at: s.at, how: s.how });
      }
    }
    return out;
  }
  /** Otwarte decyzje danej sesji (łącznik zdarzeń dopasowuje je do PostToolUse; `hosted` pomija). */
  openFor(sessionId: string): { requestId: string; tool: string; agentId: string | null; toolUseId: string | null; toolInput: Record<string, unknown>; hosted: boolean; createdAt: number }[] {
    const out = [];
    for (const p of this.pending.values()) {
      if (p.input.session_id !== sessionId) continue;
      out.push({ requestId: p.request.id, tool: p.input.tool_name, agentId: p.input.agent_id ?? null,
        toolUseId: p.input.tool_use_id ?? null, toolInput: p.input.tool_input, hosted: p.hosted, createdAt: p.createdAt });
    }
    return out;
  }
  /** Pytanie tej sesji oddane bez odpowiedzi i nadal otwarte w terminalu; null = brak albo starsze niż TTL. */
  terminalAsk(sessionId: string): TerminalAsk | null {
    const t = this.terminalAsks.get(sessionId);
    if (!t) return null;
    if (this.now() - t.at > TERMINAL_ASK_TTL_MS) {
      this.terminalAsks.delete(sessionId);
      return null;
    }
    return t;
  }
  /** Okno pytania w terminalu zamknięte albo nieaktualne. `agentId` podany = tylko pytanie tego (sub)agenta. */
  forgetTerminalAsk(sessionId: string, agentId?: string | null): void {
    const t = this.terminalAsks.get(sessionId);
    if (t && (agentId === undefined || t.agentId === agentId)) this.terminalAsks.delete(sessionId);
  }
  hasPending(sessionId: string): boolean {
    return [...this.pending.values()].some((p) => p.input.session_id === sessionId);
  }

  enqueue(raw: unknown, finish: (output: object, how: SettleHow) => void, opts: EnqueueOptions = {}): { requestId: string; cancel: () => void } {
    if (this.stopped) throw new BridgeError(503, "bridge closed");
    const now = this.now();
    const hosted = opts.hosted === true;
    // Jawny limit przycięty do zakresu; zły (NaN, ±∞, nie-liczba) albo brak = limit instancji.
    const timeoutMs = typeof opts.timeoutMs === "number" && Number.isFinite(opts.timeoutMs)
      ? Math.min(REQUEST_TIMEOUT_MAX_MS, Math.max(REQUEST_TIMEOUT_MIN_MS, opts.timeoutMs))
      : this.timeoutMs;
    const input = validateInput(raw, now);
    const request = makeRequest(input);
    for (const [key, at] of this.recent) if (now - at > REPLAY_TTL) this.recent.delete(key);
    const keys = [`nonce:${input.bridge_request_id}`];
    if (input.tool_use_id) keys.push(`tool:${input.session_id}:${input.agent_id ?? ""}:${input.hook_event_name}:${input.tool_use_id}`);
    if (keys.some((k) => this.recent.has(k))) throw new BridgeError(409, "duplicate hook request");
    if (this.pending.size >= MAX_PENDING) throw new BridgeError(503, "too many pending requests");
    for (const key of keys) this.recent.set(key, now);
    while (this.recent.size > MAX_RECENT) this.recent.delete(this.recent.keys().next().value!);
    // Nowa decyzja tej sesji: poprzednie okno pytania w terminalu już nie stoi.
    this.terminalAsks.delete(input.session_id);
    if (!hosted && DIALOG_TOOLS.has(input.tool_name)) {
      // Nowy plan/pytanie tej sesji i agenta = poprzednie okno tego narzędzia zamknięte w terminalu.
      // Bez tego stara karta zasłaniałaby nową (jedna karta na sesję), a jej „Approve” trafiałby
      // do hooka, którego Claude już nie czyta. Decyzje hostowane nie mają terminala: nowa hostowana
      // nie zamyka niczego, a hostowanej nie zamyka nowe okno z hooka (D1-31).
      for (const [id, p] of [...this.pending]) {
        if (!p.hosted && p.input.session_id === input.session_id && p.input.tool_name === input.tool_name
          && (p.input.agent_id ?? "") === (input.agent_id ?? "")) this.settle(id, {}, "terminal");
      }
    }
    const timer = setTimeout(() => this.settle(request.id, {}, "timeout"), timeoutMs);
    timer.unref?.();
    this.pending.set(request.id, { input, request, createdAt: now, timeoutMs, hosted, timer, finish });
    return { requestId: request.id, cancel: () => this.settle(request.id, {}, "disconnect") };
  }

  /** Rozstrzyga oczekujący hook podaną odpowiedzią (`{}` = brak decyzji; okno w terminalu zostaje
   *  albo już zniknęło). Nieznany lub już rozstrzygnięty requestId = no-op (idempotentne). */
  settle(requestId: string, output: object, how: SettleHow = "released"): void {
    const p = this.pending.get(requestId);
    if (!p) return;
    this.pending.delete(requestId);
    clearTimeout(p.timer);
    const at = this.now();
    const info: SettledInfo = { requestId, sessionId: p.input.session_id, type: p.request.type, tool: p.input.tool_name, how, at };
    for (const [id, s] of this.closedLog) { if (at - s.at <= SETTLED_TTL && this.closedLog.size < MAX_SETTLED) break; this.closedLog.delete(id); }
    this.closedLog.set(requestId, info);
    if (!p.hosted && p.request.type === "question" && p.request.questions?.length && TERMINAL_ASK_HOWS.has(how)) {
      const sid = p.input.session_id;
      this.terminalAsks.delete(sid);
      this.terminalAsks.set(sid, { sessionId: sid, agentId: p.input.agent_id ?? null, questions: p.request.questions, at,
        key: askKey(requestId) });
      while (this.terminalAsks.size > MAX_TERMINAL_ASKS) this.terminalAsks.delete(this.terminalAsks.keys().next().value!);
    }
    p.finish(output, how);
    for (const listener of [...this.listeners]) { try { listener(info); } catch { /* słuchacz nie zmienia wyniku */ } }
  }

  release(how: SettleHow = "released"): void {
    for (const id of [...this.pending.keys()]) this.settle(id, {}, how);
  }

  close(): void {
    this.stopped = true;
    this.release("closed");
    this.terminalAsks.clear();
  }

  /** One visible decision per session, in arrival order. Remaining parallel
   * hooks appear after the previous decision is resolved. */
  decorate(agents: DockAgent[]): DockAgent[] {
    const rows = agents.map((a) => ({ ...a }));
    const shown = new Set<string>();
    for (const p of this.pending.values()) {
      const sid = p.input.session_id;
      if (shown.has(sid)) continue;
      shown.add(sid);
      let row = rows.find((a) => a.sessionId === sid || a.id === `c:${sid}`);
      if (!row) {
        row = { id: `c:${sid}`, sessionId: sid,
          name: p.input.cwd?.split("/").filter(Boolean).pop() || `Claude · ${sid.slice(0, 8)}`,
          glyphSvg: "", group: "needs", kind: "interactive", detail: { kind: "confirm", text: "" },
          meta: "Claude Code · połączenie hook", certainty: "certain", ageMs: 0,
          elapsedMs: null, inPlugin: false, active: false, workflows: [], where: "Claude Code",
          verdict: null, judging: false, empty: false, nudge: null, lastNudge: null };
        rows.push(row);
      }
      row.request = p.request;
      // Żywa decyzja z haka: odpowiedź z karty dociera do agenta, więc wiersz Codexa nie odsyła do Codexa.
      delete row.pendingCodexAction;
      row.group = "needs";
      row.empty = false;
      row.certainty = "certain";
      row.ageMs = this.now() - p.createdAt;
      row.detail = { kind: p.request.type === "question" ? "answer" : p.request.type === "plan" ? "decide" : "confirm",
        text: p.request.summary };
      row.nudge = null;
      row.canRetry = false;
    }
    return rows;
  }

  respond(raw: unknown, agents: DockAgent[]): { ok: true } {
    if (!object(raw) || !text(raw.id, 160) || !text(raw.requestId, 160)) throw new BridgeError(400, "invalid response");
    const p = this.pending.get(raw.requestId);
    if (!p) {
      const how = this.settledHow(raw.requestId);
      throw new BridgeError(409, how === "terminal" ? "answered in terminal"
        : how === "disconnect" ? "closed in terminal" : "request expired or already answered");
    }
    // Match the row visible now, not just a session-id prefix supplied by the client.
    const row = this.decorate(agents).find((a) => a.id === raw.id);
    if (!row || row.request?.id !== raw.requestId) throw new BridgeError(409, "request does not belong to this agent");
    // Limit tego żądania, nie instancji: decyzja zadania (30 min) nie wygasa po 10 min hooka.
    if (this.now() - p.createdAt >= p.timeoutMs) {
      this.settle(p.request.id, {}, "timeout");
      throw new BridgeError(409, "request expired");
    }
    const { type } = p.request;
    const action = raw.action;
    if ((type === "permission" && action !== "allow" && action !== "deny")
      || (type === "question" && action !== "answer" && action !== "deny")
      || (type === "plan" && action !== "allow" && action !== "deny" && action !== "feedback")) {
      throw new BridgeError(400, "unsupported action for this request");
    }
    if (raw.feedback !== undefined && (typeof raw.feedback !== "string" || raw.feedback.length > 8192)) {
      throw new BridgeError(400, "invalid feedback");
    }
    const feedback = typeof raw.feedback === "string" ? raw.feedback.trim() : "";
    if (action === "feedback" && !feedback) throw new BridgeError(400, "feedback is required");
    const denied = action === "deny" || action === "feedback";
    // „Keep planning” z notatką = deny z message: Claude dostaje notatkę i planuje dalej
    // (sonda S0 na Claude Code 2.1.303, wynik w raporcie kroku).
    const reason = feedback || "Użytkownik odmówił na tablicy agentów.";
    let updatedInput: Record<string, unknown> | undefined;
    if (action === "answer") {
      if (!object(raw.answers)) throw new BridgeError(400, "answers are required");
      const qs = p.request.questions!;
      const provided = raw.answers;
      if (Object.keys(provided).length !== qs.length || qs.some((q) => !text(provided[q.question], 8192))) {
        throw new BridgeError(400, "answer every question with non-empty text");
      }
      const answers: Record<string, string> = Object.create(null);
      for (const q of qs) answers[q.question] = (raw.answers[q.question] as string).trim();
      if (Object.values(answers).some((a) => !a)) throw new BridgeError(400, "empty answer");
      // Multi-select answers use the documented comma-separated label string.
      // Free text is valid too, just like Claude's "Other" answer.
      updatedInput = { ...p.input.tool_input, answers };
    } else if (type === "plan" && action === "allow") {
      updatedInput = { ...p.input.tool_input };
    }
    const output = { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: denied
      ? { behavior: "deny", message: reason }
      : { behavior: "allow", ...(updatedInput ? { updatedInput } : {}) } } };
    this.settle(p.request.id, output, "board");
    return { ok: true };
  }
}
