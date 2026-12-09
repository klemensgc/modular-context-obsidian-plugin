/** Reduktor stanu sesji agentów (Claude Code, Codex). Źródłem faktów są hooki;
 *  polling CLI (`claude agents --json --all`), lista procesów i dotknięcia
 *  rolloutu Codexa tylko uzgadniają stan. Czysta funkcja: bez zegara (czas
 *  wyłącznie z `ev.at`), bez fs, bez sortowania zdarzeń. Nowe obiekty powstają
 *  tylko dla zmienionych sesji; gdy nic się nie zmieniło, wraca ten sam `state`.
 *
 *  Poufność: rekord nie przechowuje treści promptów, tool_input ani
 *  tool_response — tylko nazwy narzędzi, identyfikatory i krótki początek
 *  ostatniej odpowiedzi asystenta (`lastStop.messageHead`, ≤160 znaków). */

export type Phase = "idle" | "working" | "waiting" | "blocked" | "ended";
export type AgentKind = "claude" | "codex";
export type PhaseSrc = "hook" | "cli" | "rollout" | "restored";
export type Certainty = "certain" | "probable" | "guess";
export type StartSource = "startup" | "resume" | "clear" | "compact" | "fork";
/** Tryb uprawnień sesji z hooka (`permission_mode`, WP-GLAUKA-ROZMOWA §5.7): sama nazwa trybu, bez treści. */
export type PermissionMode = "default" | "acceptEdits" | "plan" | "bypassPermissions" | "dontAsk";
/** Kto rozstrzyga prośby o zgodę sesji Codexa: człowiek albo automatyczny recenzent Codexa. */
export type CodexReviewer = "user" | "auto";
export const PERMISSION_MODES: readonly PermissionMode[] = ["default", "acceptEdits", "plan", "bypassPermissions", "dontAsk"];

export interface SessionTerminal {
  mcTerminalId: string | null;
  termSessionId: string | null;
  termProgram: string | null;
  tty: string | null;
}

export interface SessionRec {
  sid: string;
  agent: AgentKind;
  cwd: string | null;
  title: string | null;
  model: string | null;
  phase: Phase;
  phaseSrc: PhaseSrc;
  certainty: Certainty;
  /** Krótki opis dla UI: 'dialog w terminalu', 'compacting', nazwa narzędzia… */
  detail: string;
  turnStartedAt: number | null;
  lastHookAt: number | null;
  lastEventAt: number;
  waitTool: { toolUseId: string | null; toolName: string | null } | null;
  /** requestId otwartych decyzji w mostku (control-bridge). Nigdy nie odtwarzane z dysku. */
  pending: string[];
  /** Część `pending` należąca do subagentów (agent_id z PermissionRequest). Koniec tury sesji
   *  głównej (prompt, Stop, StopFailure) ich nie wypiera — subagent w tle działa dalej i jego
   *  decyzja nie zniknęła; wypiera je SubagentStop tego agenta albo koniec sesji/procesu.
   *  Nigdy nie odtwarzane z dysku. */
  subPending: { requestId: string; agentId: string }[];
  subagents: string[];
  /** Rośnie przy każdej zmianie pól rekordu. */
  rev: number;
  terminal: SessionTerminal;
  transcriptPath: string | null;
  endedAt: number | null;
  /** Kto zakończył sesję: 'hook' (SessionEnd — twardo) albo 'proc' (zniknął proces —
   *  miękko: hook nowszy niż endedAt przywraca sesję). null = sesja żyje. */
  endedBy: "hook" | "proc" | null;
  hookError: string | null;
  lastStop: { at: number; messageHead: string | null } | null;
  startedAt: number;
  // ── Pola spoza specyfikacji kroku 6, potrzebne adapterowi state→DockAgent i uzgadnianiu ──
  /** Rodzaj sesji wg CLI ('interactive' | 'background'); null = nieznany. */
  kind: string | null;
  /** Ostatni pid z proc.sync; null = nieznany (albo proces zniknął). */
  pid: number | null;
  // ── Pola techniczne (TECH_KEYS): ich zmiana nie podbija rev — nic widocznego się nie dzieje ──
  /** Liczba kolejnych cli.sync z fazą niezgodną z hookami (przy starym hooku). */
  cliDisagree: number;
  /** Sesja była na liście procesów w którymś proc.sync (niezależnie od tego, czy znamy pid). */
  inProc: boolean;
  /** Liczba kolejnych proc.sync, w których sesji (widzianej wcześniej) zabrakło. */
  procMissing: number;
  /** Ostatni `permission_mode` z hooka (§5.7); brak/null = nieznany (stary hook, Codex). */
  permissionMode?: PermissionMode | null;
  /** Kto rozstrzyga prośby o zgodę tej sesji Codexa (`approvals_reviewer` z pliku sesji): `user` = człowiek, `auto` =
   *  automatyczny recenzent Codexa (`auto_review`); brak/null = nieznane. Nie trafia na dysk. */
  codexReviewer?: CodexReviewer | null;
  /** Liczba poleceń w tle (`background_tasks` ze statusem `running`) z ostatniego Stop; sam licznik, bez polecenia i
   *  opisu. Faza zostaje zwykła (po Stop `idle`): wiersz dostaje tylko dopisek, póki Stop następnej tury (zwykle tej z
   *  `<task-notification>`) nie poda innej liczby, w granicy `BACKGROUND_NOTE_MAX_MS`. Brak/0 = nic w tle. Nie trafia
   *  na dysk. */
  background?: number;
}

export interface State {
  sessions: Record<string, SessionRec>;
  rev: number;
  /** requestId wyparte przez OSTATNIE wywołanie reduce (prompt, koniec tury, nowy start
   *  sesji, koniec sesji/procesu). Mostek rozstrzyga je pustą odpowiedzią `{}`. */
  lastSuperseded: string[];
}

export interface TerminalMeta {
  mcTerminalId?: string | null;
  termSessionId?: string | null;
  termProgram?: string | null;
}

/** Pola wspólne zdarzeń z hooków: metadane uzupełniają rekord, gdy go brakuje. */
interface HookBase {
  sid: string;
  agent: AgentKind;
  at: number;
  cwd?: string | null;
  transcriptPath?: string | null;
  terminal?: TerminalMeta;
  /** `permission_mode` z payloadu (tylko gdy hook go niesie). */
  permissionMode?: PermissionMode | null;
}

export interface CliSessionInfo {
  sid: string;
  /** Stan z CLI ('working' | 'blocked' | 'done' | 'running' | 'waiting' | 'idle'…); null = brak. */
  state: string | null;
  name: string | null;
  cwd: string | null;
  kind: string | null;
  startedAt: number | null;
}

export interface ProcSessionInfo {
  sid: string;
  pid: number | null;
  tty: string | null;
}

export type AgentEvent =
  | (HookBase & { kind: "session.start"; cwd: string | null; source: StartSource; title?: string | null; model?: string | null })
  | (HookBase & { kind: "prompt" })
  | (HookBase & { kind: "decision.requested"; requestId: string; toolName: string; toolUseId?: string | null; agentId?: string | null })
  | (HookBase & { kind: "decision.answered"; requestId: string })
  | (HookBase & { kind: "decision.passthrough"; requestId: string })
  /** S0: decyzję rozstrzygnął człowiek w terminalu agenta. `disconnect` = Claude sam zerwał hook
   *  (Esc/Ctrl+C w oknie zgody: „Interrupted · What should Claude do instead?”) — sesja czeka na
   *  prompt, nie na dialog; `terminal` = dowód z PostToolUse/promptu/Stopu (fazę ustawił on). */
  /** `moved-on` = ten sam agent poszedł dalej bez odpowiedzi z tablicy (hook-intake: `movedOnEvidence`): okna nie ma,
   *  sesja pracuje. */
  | (HookBase & { kind: "decision.resolved"; requestId: string; how: "terminal" | "disconnect" | "moved-on" })
  /** PreToolUse bez mostka — sygnał życia i nazwa bieżącego narzędzia (rozszerzenie tabeli). */
  | (HookBase & { kind: "tool.pre"; toolName: string; toolUseId?: string | null })
  | (HookBase & { kind: "tool.post"; toolName: string; toolUseId?: string | null; failed: boolean })
  /** PermissionRequest Claude'a bez mostka: dialog w terminalu (rozszerzenie tabeli). */
  | (HookBase & { kind: "permission.shown"; toolName: string; toolUseId?: string | null })
  | (HookBase & { kind: "notification"; type: string })
  | (HookBase & { kind: "stop"; messageHead?: string | null; background?: number })
  | (HookBase & { kind: "stop.failure"; error: string })
  | (HookBase & { kind: "subagent.start"; agentId: string })
  | (HookBase & { kind: "subagent.stop"; agentId: string })
  | (HookBase & { kind: "compact.pre" })
  | (HookBase & { kind: "compact.post" })
  | (HookBase & { kind: "session.end"; reason: string })
  | (HookBase & { kind: "codex.permission"; toolName?: string | null; toolUseId?: string | null })
  | (HookBase & { kind: "codex.stop"; messageHead?: string | null })
  | (HookBase & { kind: "codex.interrupt" })
  | { kind: "codex.metadata"; sid: string; at: number; title?: string; model?: string; permissionMode?: PermissionMode;
      reviewer?: CodexReviewer | null }
  | { kind: "codex.rollout"; sid: string; at: number; phase: "working" | "idle"; completed: boolean }
  | { kind: "cli.sync"; at: number; sessions: CliSessionInfo[] }
  | { kind: "proc.sync"; at: number; sessions: ProcSessionInfo[] }
  | { kind: "rollout.touch"; sid: string; at: number; mtime: number }
  /** Snapshot z dysku (string JSON albo obiekt); dokłada sesje, których stan jeszcze nie zna. */
  | { kind: "restore"; at: number; snapshot: unknown };

type HookEvent = Extract<AgentEvent, HookBase>;

/** Hook starszy niż tyle przy niezgodnej fazie pozwala CLI ją nadpisać (2. kolejny sync). */
export const CLI_OVERRIDE_AFTER_MS = 20_000;
/** Najdłużej pokazywany dopisek o poleceniu w tle po Stop (serwer albo obserwator plików nie kończą się same). */
export const BACKGROUND_NOTE_MAX_MS = 30 * 60_000;

/** Tura skończona Stopem, a polecenie w tle z tego Stopu nadal biegnie (w granicy `BACKGROUND_NOTE_MAX_MS`). Tylko
 *  dopisek wiersza: faza zostaje `idle`, więc wysyłka promptu, przerwanie i baner „skończył” działają jak po każdej turze. */
export function backgroundRunning(rec: Pick<SessionRec, "background" | "phase" | "lastStop">, at: number): boolean {
  return (rec.background ?? 0) > 0 && rec.phase === "idle" && rec.lastStop !== null
    && at - rec.lastStop.at < BACKGROUND_NOTE_MAX_MS;
}
/** Zniknięty pid kończy sesję hookową dopiero, gdy ostatni hook jest starszy niż tyle. */
export const PROC_GONE_AFTER_MS = 5_000;
/** …i dopiero przy tylu kolejnych proc.sync bez sesji (histereza na chwilowe potknięcie ps). */
export const PROC_GONE_STREAK = 2;
/** rollout.touch zdejmuje 'waiting' Codexa tylko, gdy mtime jest o tyle nowszy niż ostatnie
 *  zdarzenie — zapis rolloutu tuż po hooku PermissionRequest to jeszcze ten sam dialog. */
export const ROLLOUT_MARGIN_MS = 1_500;
/** @deprecated stara nazwa ROLLOUT_MARGIN_MS (krok 6). */
export const ROLLOUT_GRACE_MS = ROLLOUT_MARGIN_MS;
/** Zakończone (i martwe) sesje starsze niż tyle nie wracają z dysku. */
export const RESTORE_MAX_AGE_MS = 7 * 24 * 3600_000;
export const MESSAGE_HEAD_MAX = 160;

const EMPTY: string[] = [];

export function emptyState(): State {
  return { sessions: {}, rev: 0, lastSuperseded: EMPTY };
}

/** Źródła żywych sesji: `live` = rekordy bez `endedAt`,
 *  `hooked` = żywe z co najmniej jednym zdarzeniem hooka (`lastHookAt`), `cliOnly` = żywe znane wyłącznie
 *  z listy agentów (`claude agents`) albo procesów — sesje sprzed instalacji hooków: mają wiersz, ale bez
 *  zdarzeń na żywo („Restart running sessions to see live status”). Tylko odczyt. */
export function sessionSources(state: State | null | undefined): { live: number; hooked: number; cliOnly: number } {
  let live = 0;
  let hooked = 0;
  for (const rec of Object.values(state?.sessions ?? {})) {
    if (rec.endedAt !== null) continue;
    live += 1;
    if (rec.lastHookAt !== null) hooked += 1;
  }
  return { live, hooked, cliOnly: live - hooked };
}

// ───────────────────────── pomocnicze ─────────────────────────

function same(a: unknown, b: unknown): boolean {
  if (a === b) return true;
  if (!a || !b || typeof a !== "object" || typeof b !== "object") return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  if (Array.isArray(a)) {
    const bb = b as unknown[];
    return a.length === bb.length && a.every((x, i) => same(x, bb[i]));
  }
  const ka = Object.keys(a as object);
  const kb = Object.keys(b as object);
  return ka.length === kb.length
    && ka.every((k) => same((a as Record<string, unknown>)[k], (b as Record<string, unknown>)[k]));
}

/** Liczniki uzgadniania — zmieniają rekord, ale nie to, co widzi UI, więc nie podbijają rev. */
const TECH_KEYS: ReadonlySet<keyof SessionRec> = new Set<keyof SessionRec>(["cliDisagree", "inProc", "procMissing", "codexReviewer"]);

/** Nowy rekord tylko wtedy, gdy któreś pole naprawdę się zmienia; rev+1 tylko przy polu
 *  nietechnicznym (zmiana samych liczników daje nowy obiekt z tym samym rev). */
function patch(rec: SessionRec, p: Partial<SessionRec>): SessionRec {
  const changed = (Object.keys(p) as (keyof SessionRec)[]).filter((k) => !same(rec[k], p[k]));
  if (!changed.length) return rec;
  const visible = changed.some((k) => !TECH_KEYS.has(k));
  return { ...rec, ...p, rev: visible ? rec.rev + 1 : rec.rev };
}

function newRec(sid: string, agent: AgentKind, at: number): SessionRec {
  return {
    sid, agent, cwd: null, title: null, model: null,
    phase: "idle", phaseSrc: "hook", certainty: "guess", detail: "",
    turnStartedAt: null, lastHookAt: null, lastEventAt: at,
    waitTool: null, pending: [], subPending: [], subagents: [], rev: 0,
    terminal: { mcTerminalId: null, termSessionId: null, termProgram: null, tty: null },
    transcriptPath: null, endedAt: null, endedBy: null, hookError: null, lastStop: null, startedAt: at,
    kind: null, pid: null, cliDisagree: 0, inProc: false, procMissing: 0,
  };
}

function mergeTerminal(cur: SessionTerminal, t: TerminalMeta | undefined, overwrite: boolean): SessionTerminal {
  if (!t) return cur;
  const pick = (old: string | null, v: string | null | undefined) =>
    v === undefined || v === null ? old : overwrite || old === null ? v : old;
  const next = {
    mcTerminalId: pick(cur.mcTerminalId, t.mcTerminalId),
    termSessionId: pick(cur.termSessionId, t.termSessionId),
    termProgram: pick(cur.termProgram, t.termProgram),
    tty: cur.tty,
  };
  return same(next, cur) ? cur : next;
}

/** Każde przyjęte zdarzenie z hooka: znak życia, hooki rządzą rekordem,
 *  brakujące metadane uzupełnione (nadpisuje je dopiero session.start). */
function hookCommon(rec: SessionRec, ev: HookEvent): Partial<SessionRec> {
  return {
    lastHookAt: Math.max(rec.lastHookAt ?? ev.at, ev.at),
    lastEventAt: Math.max(rec.lastEventAt, ev.at),
    phaseSrc: "hook",
    cliDisagree: 0,
    cwd: rec.cwd ?? ev.cwd ?? null,
    transcriptPath: rec.transcriptPath ?? ev.transcriptPath ?? null,
    terminal: mergeTerminal(rec.terminal, ev.terminal, false),
    ...(ev.permissionMode !== undefined ? { permissionMode: ev.permissionMode } : {}),
  };
}

const without = (list: string[], id: string) => list.filter((x) => x !== id);
const withItem = (list: string[], id: string) => (list.includes(id) ? list : [...list, id]);
const dropSub = (rec: SessionRec, id: string) =>
  (rec.subPending.some((s) => s.requestId === id) ? rec.subPending.filter((s) => s.requestId !== id) : rec.subPending);

/** Koniec tury sesji głównej (prompt, Stop, StopFailure): wypiera jej decyzje, a decyzje
 *  subagentów zostawia — subagent w tle czeka dalej na swoim hooku. */
function turnEnd(rec: SessionRec): { pending: string[]; superseded: string[] } {
  if (!rec.pending.length) return { pending: [], superseded: EMPTY };
  const sub = new Set(rec.subPending.map((s) => s.requestId));
  const gone = rec.pending.filter((id) => !sub.has(id));
  return { pending: rec.pending.filter((id) => sub.has(id)), superseded: gone.length ? gone : EMPTY };
}

/** Stop/Interrupt starszy niż bieżąca tura należy do poprzedniej — przestawione zdarzenia. */
const staleEnd = (rec: SessionRec, at: number) => rec.turnStartedAt !== null && at < rec.turnStartedAt;
/** Narzędzie po ostatnim Stopie = tura, której prompt nie dotarł (start demona w trakcie tury). */
const afterStop = (rec: SessionRec, at: number) => !rec.lastStop || at > rec.lastStop.at;

function toolMatches(rec: SessionRec, toolName: string, toolUseId: string | null | undefined): boolean {
  const w = rec.waitTool;
  // Rozszerzenie tabeli: 'waiting' z samej notyfikacji nie zna narzędzia — każde
  // zakończone narzędzie znaczy, że dialog został rozstrzygnięty.
  if (!w) return rec.phase === "waiting";
  if (toolUseId && w.toolUseId) return toolUseId === w.toolUseId;
  // Czekanie bez id (PermissionRequest nie niesie tool_use_id, a PostToolUse niesie):
  // dopasowanie po nazwie narzędzia, niezależnie od tego, czy tool.post ma id.
  if (!w.toolUseId) return toolName === w.toolName;
  // Czekanie z id, tool.post bez id — nie wiadomo, czy to to samo wywołanie.
  return false;
}

// ───────────────────────── zdarzenia z hooków ─────────────────────────

interface Step { rec: SessionRec | undefined; superseded: string[] }

function applyHook(prev: SessionRec | undefined, ev: HookEvent): Step {
  const keep: Step = { rec: prev, superseded: EMPTY };

  if (ev.kind === "session.start") {
    if (prev && prev.endedAt !== null && ev.at < prev.endedAt) return keep; // start sprzed końca
    const base = prev ?? newRec(ev.sid, ev.agent, ev.at);
    const meta: Partial<SessionRec> = {
      ...hookCommon(base, ev),
      agent: ev.agent,
      ...(ev.cwd ? { cwd: ev.cwd } : {}),
      ...(ev.title ? { title: ev.title } : {}),
      ...(ev.model ? { model: ev.model } : {}),
      ...(ev.transcriptPath ? { transcriptPath: ev.transcriptPath } : {}),
      terminal: mergeTerminal(base.terminal, ev.terminal, true),
    };
    if (ev.source === "compact") {
      return { rec: patch(base, { ...meta, ...(base.detail === "compacting" ? { detail: "" } : {}) }), superseded: EMPTY };
    }
    return {
      rec: patch(base, {
        ...meta,
        phase: "idle", certainty: "certain", detail: "", endedAt: null, endedBy: null, subagents: [], hookError: null,
        waitTool: null, pending: [], subPending: [], turnStartedAt: null, startedAt: ev.at,
        ...(ev.source === "clear" ? { lastStop: null } : {}), ...(base.background ? { background: 0 } : {}),
      }),
      // Nowy proces nie odpowie na decyzje starego (rozszerzenie tabeli).
      superseded: base.pending.length ? base.pending : EMPTY,
    };
  }

  if (ev.kind === "session.end" && !prev) return keep; // nic do zamknięcia
  // Odpowiedzi mostka dotyczą tylko znanych, otwartych decyzji.
  if ((ev.kind === "decision.answered" || ev.kind === "decision.passthrough" || ev.kind === "decision.resolved")
    && (!prev || !prev.pending.includes(ev.requestId))) return keep;
  let alive = prev;
  if (prev && prev.phase === "ended") {
    // Koniec z SessionEnd jest końcowy: wychodzi z niego wyłącznie session.start.
    // Koniec z proc.sync jest miękki: hook nowszy niż endedAt dowodzi, że proces żyje
    // (lista procesów się potknęła) — sesja wraca i zdarzenie działa jak zwykle.
    if (prev.endedBy !== "proc" || prev.endedAt === null || ev.at <= prev.endedAt) return keep;
    alive = patch(prev, { phase: "idle", certainty: "guess", detail: "", endedAt: null, endedBy: null });
  }

  const rec = alive ?? newRec(ev.sid, ev.agent, ev.at);
  const common = hookCommon(rec, ev);
  const set = (p: Partial<SessionRec>, superseded: string[] = EMPTY): Step =>
    ({ rec: patch(rec, { ...common, ...p }), superseded });

  switch (ev.kind) {
    case "prompt": {
      if (rec.lastStop && ev.at < rec.lastStop.at) return keep; // prompt sprzed Stopu
      const t = turnEnd(rec);
      return set({
        phase: "working", certainty: "certain", detail: "", turnStartedAt: ev.at,
        waitTool: null, hookError: null, subagents: [], pending: t.pending,
      }, t.superseded);
    }

    case "decision.requested":
      return set({
        phase: "blocked", certainty: "certain", detail: ev.toolName,
        pending: withItem(rec.pending, ev.requestId),
        ...(ev.agentId && !rec.subPending.some((s) => s.requestId === ev.requestId)
          ? { subPending: [...rec.subPending, { requestId: ev.requestId, agentId: ev.agentId }] } : {}),
        waitTool: { toolUseId: ev.toolUseId ?? null, toolName: ev.toolName },
      });

    case "decision.answered": {
      // Odpowiedź z mostka, nie z Claude'a — bez lastHookAt.
      const pending = without(rec.pending, ev.requestId);
      const p: Partial<SessionRec> = { pending, subPending: dropSub(rec, ev.requestId), lastEventAt: Math.max(rec.lastEventAt, ev.at) };
      // Po Stopie sesji głównej (została tylko decyzja subagenta w tle) sesja zostaje bezczynna.
      if (!pending.length && rec.phase !== "idle") Object.assign(p, { phase: "working", certainty: "certain", detail: "", waitTool: null });
      return { rec: patch(rec, p), superseded: EMPTY };
    }

    case "decision.passthrough": {
      const pending = without(rec.pending, ev.requestId);
      const p: Partial<SessionRec> = { pending, subPending: dropSub(rec, ev.requestId), lastEventAt: Math.max(rec.lastEventAt, ev.at) };
      // waitTool === null: narzędzie już się wykonało (tool.post) — dialogu nie ma.
      if (!pending.length && rec.waitTool) Object.assign(p, { phase: "waiting", certainty: "certain", detail: "dialog w terminalu" });
      return { rec: patch(rec, p), superseded: EMPTY };
    }

    case "decision.resolved": {
      const pending = without(rec.pending, ev.requestId);
      const p: Partial<SessionRec> = { pending, subPending: dropSub(rec, ev.requestId), lastEventAt: Math.max(rec.lastEventAt, ev.at) };
      // Hook zerwany przez Claude'a, a narzędzie się nie wykonało (brak tool.post): okno zamknięte
      // w terminalu odmową albo przerwaniem — sesja stoi na prompcie.
      if (!pending.length && ev.how === "disconnect" && rec.waitTool && rec.phase === "blocked") {
        Object.assign(p, { phase: "idle", certainty: "probable", detail: "przerwane w terminalu", waitTool: null });
      }
      // Agent poszedł dalej (kolejne narzędzie po prośbie): nie czeka na dialog, pracuje.
      if (!pending.length && ev.how === "moved-on" && rec.phase === "blocked") {
        Object.assign(p, { phase: "working", certainty: "certain", detail: "", waitTool: null });
      }
      return { rec: patch(rec, p), superseded: EMPTY };
    }

    case "tool.pre":
      if (rec.phase === "working") return set({ detail: ev.toolName });
      if (rec.phase === "idle" && afterStop(rec, ev.at)) return set({ phase: "working", certainty: "probable", detail: ev.toolName });
      return set({});

    case "tool.post":
      if ((rec.phase === "waiting" || rec.phase === "blocked") && toolMatches(rec, ev.toolName, ev.toolUseId)) {
        return set({ phase: "working", certainty: "certain", detail: "", waitTool: null });
      }
      if (rec.phase === "idle" && afterStop(rec, ev.at)) return set({ phase: "working", certainty: "probable", detail: ev.toolName });
      return set({});

    case "permission.shown":
      if (rec.pending.length) return set({});
      return set({ phase: "waiting", certainty: "certain", detail: "dialog w terminalu",
        waitTool: { toolUseId: ev.toolUseId ?? null, toolName: ev.toolName } });

    case "notification":
      if (ev.type === "permission_prompt" || ev.type === "agent_needs_input") {
        if (rec.pending.length) return set({});
        return set({ phase: "waiting", certainty: "certain",
          detail: ev.type === "permission_prompt" ? "dialog w terminalu" : "czeka na odpowiedź" });
      }
      if (ev.type === "idle_prompt" && rec.phase === "working" && !rec.pending.length
        && (rec.turnStartedAt === null || ev.at > rec.turnStartedAt)) {
        return set({ phase: "idle", certainty: "probable", detail: "bez Stop (idle_prompt)", waitTool: null });
      }
      return set({});

    // Koniec tury jest twardą granicą jak prompt: otwarte decyzje (np. po timeoucie hooka
    // PreToolUse po stronie agenta) są wypierane, żeby spóźniona odpowiedź mostka nie
    // przestawiła bezczynnej sesji na 'working' i nie blokowała notyfikacji.
    // Decyzje subagentów w tle zostają (turnEnd) — ich okno nie zależy od tury sesji głównej.
    // Stop z poleceniem w tle (`background`) to zwykły koniec tury; licznik z niego daje wierszowi tylko dopisek.
    case "stop":
    case "codex.stop": {
      if (staleEnd(rec, ev.at)) return keep;
      const t = turnEnd(rec);
      const bg = ev.kind === "stop" ? ev.background ?? 0 : 0;
      return set({ phase: "idle", certainty: "certain", detail: "", subagents: [], waitTool: null, pending: t.pending,
        lastStop: { at: ev.at, messageHead: ev.messageHead ?? null }, ...(bg > 0 || rec.background ? { background: bg } : {}) },
      t.superseded);
    }

    case "stop.failure": {
      if (staleEnd(rec, ev.at)) return keep;
      const t = turnEnd(rec);
      return set({ phase: "idle", certainty: "certain", detail: "", subagents: [], waitTool: null, pending: t.pending,
        hookError: ev.error, ...(rec.background ? { background: 0 } : {}) }, t.superseded);
    }

    case "codex.interrupt":
      if (staleEnd(rec, ev.at)) return keep;
      return set({ phase: "idle", certainty: "certain", detail: "", waitTool: null, pending: [], subPending: [] },
        rec.pending.length ? rec.pending : EMPTY);

    case "subagent.start":
      return set({ subagents: withItem(rec.subagents, ev.agentId),
        ...(rec.phase === "idle" ? { phase: "working" as Phase, certainty: "certain" as Certainty } : {}) });

    case "subagent.stop": {
      // Subagent skończył: jego otwarte decyzje nie dostaną już odpowiedzi.
      const gone = rec.subPending.filter((s) => s.agentId === ev.agentId).map((s) => s.requestId);
      if (!gone.length) return set({ subagents: without(rec.subagents, ev.agentId) });
      const pending = rec.pending.filter((id) => !gone.includes(id));
      return set({ subagents: without(rec.subagents, ev.agentId), pending,
        subPending: rec.subPending.filter((s) => s.agentId !== ev.agentId),
        ...(!pending.length && rec.phase === "blocked" ? { phase: "working" as Phase, detail: "", waitTool: null } : {}) }, gone);
    }

    case "compact.pre":
      return set({ phase: "working", certainty: "certain", detail: "compacting" });

    case "compact.post":
      return set({ detail: "" });

    case "session.end":
      if (ev.at < rec.startedAt) return keep; // koniec poprzedniego życia sesji
      return set({ phase: "ended", certainty: "certain", endedAt: ev.at, endedBy: "hook", detail: "", waitTool: null,
        subagents: [], pending: [], subPending: [] }, rec.pending.length ? rec.pending : EMPTY);

    case "codex.permission":
      return set({ phase: "waiting", certainty: "certain", detail: "dialog w terminalu (Codex)",
        waitTool: ev.toolName || ev.toolUseId ? { toolUseId: ev.toolUseId ?? null, toolName: ev.toolName ?? null } : null });
  }
}

// ───────────────────────── uzgadnianie ─────────────────────────

/** Faza z CLI. Nazwy z dokumentacji kroku + realne wartości `claude agents --json`
 *  (state: working | blocked | done, status: busy | idle | waiting). */
export function cliPhase(state: string | null | undefined): { phase: Phase; known: boolean } {
  switch (state) {
    case "running": case "working": case "busy": return { phase: "working", known: true };
    case "waiting": case "needs_input": case "blocked": return { phase: "waiting", known: true };
    case "idle": case "done": return { phase: "idle", known: true };
    default: return { phase: "idle", known: false };
  }
}

const samePhase = (a: Phase, b: Phase) => a === b || ((a === "blocked" || a === "waiting") && (b === "blocked" || b === "waiting"));

function applyCli(prev: SessionRec | undefined, s: CliSessionInfo, at: number): SessionRec {
  const { phase, known } = cliPhase(s.state);
  const certainty: Certainty = known ? "probable" : "guess";
  const meta: Partial<SessionRec> = {
    ...(s.name ? { title: s.name } : {}),
    ...(s.kind ? { kind: s.kind } : {}),
  };
  if (!prev) {
    const rec = newRec(s.sid, "claude", s.startedAt ?? at);
    return { ...rec, ...meta, cwd: s.cwd || null, phase, phaseSrc: "cli", certainty, rev: 1 };
  }
  meta.cwd = prev.cwd ?? (s.cwd || null);
  if (prev.phase === "ended") return patch(prev, meta);
  if (prev.phaseSrc !== "hook") {
    return patch(prev, { ...meta, phase, phaseSrc: "cli", certainty,
      ...(phase !== prev.phase ? { detail: "", waitTool: null } : {}) });
  }
  // Sesja hookowa: CLI daje metadane; fazę nadpisuje tylko przy starym hooku i 2. niezgodności z rzędu.
  if (!known || prev.pending.length || samePhase(prev.phase, phase)) return patch(prev, { ...meta, cliDisagree: 0 });
  const stale = prev.lastHookAt === null || at - prev.lastHookAt > CLI_OVERRIDE_AFTER_MS;
  if (!stale) return patch(prev, { ...meta, cliDisagree: 0 });
  const n = prev.cliDisagree + 1;
  if (n < 2) return patch(prev, { ...meta, cliDisagree: n });
  return patch(prev, { ...meta, phase, phaseSrc: "cli", certainty: "probable", cliDisagree: 0, detail: "",
    ...(phase === "working" ? {} : { waitTool: null }) });
}

function applyProc(prev: SessionRec, p: ProcSessionInfo | undefined, at: number): Step {
  if (p) {
    return { rec: patch(prev, { pid: p.pid ?? prev.pid, inProc: true, procMissing: 0,
      terminal: p.tty && p.tty !== prev.terminal.tty ? { ...prev.terminal, tty: p.tty } : prev.terminal }), superseded: EMPTY };
  }
  // „Była na liście, teraz jej nie ma" — liczy się obecność na liście, nie znajomość pid.
  if (!prev.inProc || prev.phaseSrc !== "hook" || prev.phase === "ended") return { rec: prev, superseded: EMPTY };
  const quiet = prev.lastHookAt === null || at - prev.lastHookAt > PROC_GONE_AFTER_MS;
  if (!quiet) return { rec: patch(prev, { procMissing: 0 }), superseded: EMPTY };
  const missing = prev.procMissing + 1;
  if (missing < PROC_GONE_STREAK) return { rec: patch(prev, { procMissing: missing }), superseded: EMPTY };
  return {
    rec: patch(prev, { phase: "ended", certainty: "certain", endedAt: at, endedBy: "proc", pid: null, detail: "",
      waitTool: null, subagents: [], pending: [], subPending: [], inProc: false, procMissing: 0 }),
    superseded: prev.pending.length ? prev.pending : EMPTY,
  };
}

// ───────────────────────── reduce ─────────────────────────

function commit(state: State, changed: Record<string, SessionRec>, superseded: string[]): State {
  const sids = Object.keys(changed).filter((sid) => changed[sid] !== state.sessions[sid]);
  if (!sids.length) {
    if (!superseded.length && !state.lastSuperseded.length) return state;
    if (!superseded.length) return { ...state, lastSuperseded: EMPTY };
  }
  const sessions = sids.length ? { ...state.sessions } : state.sessions;
  for (const sid of sids) sessions[sid] = changed[sid];
  // rev stanu rośnie tylko, gdy któraś sesja zmieniła coś widocznego (jej rev) albo doszła nowa.
  const bump = sids.some((sid) => !state.sessions[sid] || state.sessions[sid].rev !== changed[sid].rev);
  return { sessions, rev: bump ? state.rev + 1 : state.rev, lastSuperseded: superseded.length ? superseded : EMPTY };
}

export function reduce(state: State, ev: AgentEvent): State {
  switch (ev.kind) {
    case "codex.metadata": {
      const rec = state.sessions[ev.sid];
      if (!rec || rec.agent !== "codex") return state;
      const title = typeof ev.title === "string" && ev.title.trim() && !/[\x00-\x1f\x7f]/.test(ev.title) ? ev.title.trim().slice(0, 240) : undefined;
      const model = typeof ev.model === "string" && /^[\w.:-]{1,100}$/.test(ev.model) ? ev.model : undefined;
      const permissionMode = ev.permissionMode && PERMISSION_MODES.includes(ev.permissionMode) ? ev.permissionMode : undefined;
      const reviewer = ev.reviewer === null || ev.reviewer === "user" || ev.reviewer === "auto" ? ev.reviewer : undefined;
      return commit(state, { [ev.sid]: patch(rec, { ...(title ? { title } : {}), ...(model ? { model } : {}), ...(permissionMode ? { permissionMode } : {}),
        ...(reviewer !== undefined ? { codexReviewer: reviewer } : {}) }) }, EMPTY);
    }
    case "codex.rollout": {
      const rec = state.sessions[ev.sid];
      if (!rec || rec.agent !== "codex" || !Number.isFinite(ev.at) || ev.at < rec.lastEventAt) return state;
      // Po restarcie ta sama ostatnia linia może potwierdzić zapisaną fazę. Remis z hookiem wygrywa hook.
      if (ev.at === rec.lastEventAt && (rec.phaseSrc !== "restored" || rec.phase !== ev.phase || rec.lastHookAt === ev.at)) return state;
      // Zdarzenie z pliku nie wypiera nowszego hooka ani nie odtwarza starych decyzji.
      return commit(state, { [ev.sid]: patch(rec, {
        phase: ev.phase, phaseSrc: "rollout", certainty: "certain", lastEventAt: ev.at,
        endedAt: null, endedBy: null, detail: "", waitTool: null,
        ...(ev.phase === "working" ? { turnStartedAt: ev.at } : {}),
        ...(ev.completed ? { lastStop: { at: ev.at, messageHead: null } } : ev.phase === "idle" ? { lastStop: null } : {}),
      }) }, EMPTY);
    }
    case "cli.sync": {
      const changed: Record<string, SessionRec> = {};
      for (const s of ev.sessions) {
        if (!s || typeof s.sid !== "string" || !s.sid) continue;
        changed[s.sid] = applyCli(changed[s.sid] ?? state.sessions[s.sid], s, ev.at);
      }
      return commit(state, changed, EMPTY);
    }
    case "proc.sync": {
      const live = new Map<string, ProcSessionInfo>();
      for (const s of ev.sessions) if (s && typeof s.sid === "string") live.set(s.sid, s);
      const changed: Record<string, SessionRec> = {};
      const superseded: string[] = [];
      for (const [sid, rec] of Object.entries(state.sessions)) {
        const step = applyProc(rec, live.get(sid), ev.at);
        if (step.rec && step.rec !== rec) changed[sid] = step.rec;
        superseded.push(...step.superseded);
      }
      return commit(state, changed, superseded);
    }
    case "rollout.touch": {
      // Tylko 'waiting' reaguje na dotknięcie rolloutu; w innych fazach nic (także lastEventAt)
      // się nie zmienia — inaczej każdy zapis rolloutu podbijałby rev bez zmiany w UI.
      const rec = state.sessions[ev.sid];
      if (!rec || rec.phase !== "waiting" || !(ev.mtime > rec.lastEventAt + ROLLOUT_MARGIN_MS)) return commit(state, {}, EMPTY);
      return commit(state, { [ev.sid]: patch(rec, { lastEventAt: ev.mtime, phase: "working", certainty: "probable",
        detail: "", waitTool: null }) }, EMPTY);
    }
    case "restore": {
      const restored = restoreFromStorage(ev.snapshot, ev.at);
      const changed: Record<string, SessionRec> = {};
      for (const [sid, rec] of Object.entries(restored.sessions)) if (!state.sessions[sid]) changed[sid] = rec;
      return commit(state, changed, EMPTY);
    }
    default: {
      const prev = state.sessions[ev.sid];
      const step = applyHook(prev, ev);
      let rec = step.rec;
      if (rec && !prev && rec.rev < 1) rec = { ...rec, rev: 1 };
      return commit(state, rec && rec !== prev ? { [ev.sid]: rec } : {}, step.superseded);
    }
  }
}

// ───────────────────────── zapis i odtworzenie ─────────────────────────

const SNAPSHOT_VERSION = 1;

/** JSON do zapisu na dysku: bez pending (decyzje mostka nie przeżywają restartu), bez licznika poleceń w tle (dopisek
 *  nie wraca po restarcie) i bez pól technicznych uzgadniania. */
export function snapshotForStorage(state: State): string {
  const sessions = Object.values(state.sessions).map((r) => {
    const { pending: _p, subPending: _s, cliDisagree: _c, inProc: _i, procMissing: _m, background: _b, ...rest } = r;
    return rest;
  });
  return JSON.stringify({ v: SNAPSHOT_VERSION, rev: state.rev, sessions });
}

const str = (v: unknown): string | null => (typeof v === "string" && v ? v : null);
const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const strList = (v: unknown): string[] => (Array.isArray(v) ? v.filter((x): x is string => typeof x === "string" && !!x) : []);
const PHASES: Phase[] = ["idle", "working", "waiting", "blocked", "ended"];

function restoreRec(r: unknown, now: number): SessionRec | null {
  if (!r || typeof r !== "object") return null;
  const o = r as Record<string, unknown>;
  const sid = str(o.sid);
  if (!sid) return null;
  const agent: AgentKind = o.agent === "codex" ? "codex" : "claude";
  const endedAt = num(o.endedAt);
  const lastEventAt = num(o.lastEventAt) ?? num(o.startedAt) ?? 0;
  // Zakończone dawno — pomiń; także sesja milcząca od 7 dni (rozszerzenie: nie żyje wiecznie na dysku).
  if (endedAt !== null && now - endedAt > RESTORE_MAX_AGE_MS) return null;
  if (now - lastEventAt > RESTORE_MAX_AGE_MS) return null;
  let phase: Phase = PHASES.includes(o.phase as Phase) ? (o.phase as Phase) : "idle";
  if (phase === "blocked") phase = "waiting"; // bez pending 'blocked' nie istnieje
  if (endedAt !== null) phase = "ended";
  const t = o.terminal && typeof o.terminal === "object" ? (o.terminal as Record<string, unknown>) : {};
  const w = o.waitTool && typeof o.waitTool === "object" ? (o.waitTool as Record<string, unknown>) : null;
  const ls = o.lastStop && typeof o.lastStop === "object" ? (o.lastStop as Record<string, unknown>) : null;
  const lsAt = ls ? num(ls.at) : null;
  return {
    sid, agent,
    cwd: str(o.cwd), title: str(o.title), model: str(o.model),
    phase, phaseSrc: "restored", certainty: "guess",
    detail: typeof o.detail === "string" ? o.detail : "",
    turnStartedAt: num(o.turnStartedAt), lastHookAt: num(o.lastHookAt), lastEventAt,
    waitTool: w ? { toolUseId: str(w.toolUseId), toolName: str(w.toolName) } : null,
    pending: [],
    subPending: [],
    subagents: strList(o.subagents),
    rev: num(o.rev) ?? 0,
    terminal: { mcTerminalId: str(t.mcTerminalId), termSessionId: str(t.termSessionId),
      termProgram: str(t.termProgram), tty: str(t.tty) },
    transcriptPath: str(o.transcriptPath),
    endedAt,
    endedBy: endedAt === null ? null : o.endedBy === "proc" ? "proc" : "hook",
    hookError: str(o.hookError),
    lastStop: ls && lsAt !== null ? { at: lsAt, messageHead: str(ls.messageHead) } : null,
    startedAt: num(o.startedAt) ?? lastEventAt,
    kind: str(o.kind),
    pid: null, // pid po restarcie demona mógł zostać użyty ponownie przez system
    cliDisagree: 0, inProc: false, procMissing: 0,
    ...(PERMISSION_MODES.includes(o.permissionMode as PermissionMode) ? { permissionMode: o.permissionMode as PermissionMode } : {}),
  };
}

/** Odtworzenie z zapisu. Uszkodzony zapis = pusty stan; pending nigdy nie wracają. */
export function restoreFromStorage(json: unknown, now: number): State {
  let raw: unknown = json;
  if (typeof json === "string") {
    try { raw = JSON.parse(json); } catch { return emptyState(); }
  }
  if (!raw || typeof raw !== "object" || !Array.isArray((raw as Record<string, unknown>).sessions)) return emptyState();
  const o = raw as Record<string, unknown>;
  const sessions: Record<string, SessionRec> = {};
  for (const r of o.sessions as unknown[]) {
    const rec = restoreRec(r, now);
    if (rec) sessions[rec.sid] = rec;
  }
  return { sessions, rev: num(o.rev) ?? 0, lastSuperseded: EMPTY };
}
