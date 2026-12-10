/** InputService (krok 11): JEDNA ścieżka każdej wysyłki tekstu do terminala — retry „kontynuuj",
 *  nudge nadzorcy, prompt Glauki (commander) i nowe API POST /api/terminal/send.
 *
 *  Wejście {target, text, mode, rev?, caller, peer?, pin?} → wynik {outcome: sent | refused |
 *  typed-not-submitted, reason?, requestId}; potem asynchronicznie `confirmed` — UserPromptSubmit
 *  tej sesji (zdarzenie `prompt` z hooka) w ≤ 5 s po wysyłce.
 *
 *  Wywołania wewnętrzne (nudge, retry, commander) przychodzą z `pin` {termId, state} i przechodzą
 *  dzisiejsze bramki rdzenia (legacyReady = dawne coreReady + fakty hosta) bez zmian — dodaje się
 *  tylko mutex, audyt, `confirmed` i limit nudge 12/h. Wywołania api przechodzą bramki 1–12
 *  kontraktu kroku 11 (stan z reduktora dla sesji z hookami albo świeży CLI, stabilność 2 s, rev,
 *  limity 1/10 s i 12/h, własność terminala). Terminal.app osiągalny wyłącznie z api.
 *
 *  Audyt: <dockDir>/audit/input-YYYY-MM.jsonl (katalog 0700, plik 0600): kto, kiedy, do kogo,
 *  tryb, długość, wynik — NIGDY treść ani jej skrót. */
import { randomUUID } from "node:crypto";
import { appendFile, chmod, lstat, mkdir } from "node:fs/promises";
import { join } from "node:path";
import {
  COMMANDER_MAX_MESSAGE, TERMINAL_APP_MAX_CHARS, TERMINAL_LINE_MAX_CHARS, TERMINAL_UNSAFE_CHARS, validCommanderPrompt, validTerminalLine, validVerifiedText,
  type HostRefusal, type HostSendMode, type HostTerminalFact, type TerminalHost,
} from "@mc/shared";
import type { ClaudeAgentInfo, TranscriptInfo } from "./core/claude-agents";
import { dedupeClaudeAgents } from "./core/dock-model";
import type { PeerInfo } from "./core/peer-guard";
import type { ClaudeFeed } from "./dock-core";
import type { ProcTable } from "./proc-table";
import type { SessionStore } from "./session-store";
import type { SessionRec } from "./state";
import {
  screenEditorShows, screenHasEmptyPrompt, screenPromptState, TERMINAL_APP_PHASE2_MAX_ENTERS, TERMINAL_APP_SUBMIT_TEXT, type ReadTabResult, type TccState, type TerminalAppLike,
} from "./terminal-app";
import type { LogFields } from "./logger";
import type { CodexTurnState } from "./codex-session-monitor";
import { AGENT_TURNS, type AgentTurns } from "./core/agent-verdict";

/** "board" = zarezerwowane na przyszłe wysyłki z tablicy (polityka jak commander).
 *  "remote" = zalogowany telefon przez furtkę (WP-REMOTE Z9): własne limity, kubełek osobny od `api`. */
export type InputCaller = "board" | "commander" | "nudge" | "retry" | "api" | "remote" | "peer" | "peer-answer" | "own";
/** Multiplayer (experimental): a request of another person approved by the owner of this Mac (`peer`) and the
 *  answer to a request the owner sent (`peer-answer`); stage 1c: `own`, a prompt from another Mac of the same person
 *  with the role `own`. All need a one-time consent grant bound to the session and the exact text; without it the send
 *  is refused (`disabled`). All other gates apply unchanged. */
export const PEER_CALLERS: ReadonlySet<InputCaller> = new Set(["peer", "peer-answer", "own"]);
/** Wołający, których wpis robi z tury sesji obcą turę dla polecenia `modularos` (agent-verdict.ts, reguła R5): telefon,
 *  druga osoba i inny Mac. Znacznik zdejmuje dopiero lokalny UserPromptSubmit. */
export const FOREIGN_TURN_CALLERS: ReadonlySet<InputCaller> = new Set(["remote", "peer", "peer-answer", "own"]);
/** api: line | commander; wewnętrzne: tryb hosta (nudge, retry, commander). */
export type InputMode = "line" | "commander" | "nudge" | "retry";
export type InputTarget = "obsidian" | "app" | "terminal-app" | "iterm" | "other";
export type InputReason = "disabled" | "unknown-target" | "no-session" | "unsupported" | "unsupported-terminal"
  | "bad-text" | "too-long" | "multiline-unsupported" | "terminal-app-disabled" | "busy" | "rate-limited" | "restored"
  | "not-idle" | "pending" | "unstable" | "stale-cli" | "rev-mismatch" | "not-ready" | "draft"
  | "not-foreground" | "no-tab" | "changed" | "not-submitted" | "tcc" | "osascript" | "osascript-timeout" | `host-${HostRefusal}`
  | "agent-caller" | "peer-unknown" | "paste-only" | "error";
export type InputOutcome = "sent" | "refused" | "typed-not-submitted";

export interface InputRequest {
  /** sid (goły UUID albo c:<sid>) albo id wiersza p:V:T. */
  target: string;
  text: string;
  mode: InputMode;
  /** Nieprzezroczysty `rev` z GET /api/input/<id> — inny niż bieżący = rev-mismatch. */
  rev?: string;
  caller: InputCaller;
  peer?: PeerInfo | null;
  /** Tylko wywołania wewnętrzne: terminal i stan transkryptu z chwili decyzji. */
  pin?: { termId: string; state: string };
  /** Multiplayer: one-time consent grant id (required for callers `peer` and `peer-answer`). */
  grant?: string;
}

/** Multiplayer: verifier of one-time consent grants (issued only by the Multiplayer flow). */
export interface PeerGrantVerifier {
  consume(grantId: string, caller: "peer" | "peer-answer" | "own", sid: string, text: string): boolean;
}

export interface InputResult {
  outcome: InputOutcome;
  reason?: InputReason;
  requestId: string;
  target?: InputTarget;
  rev?: string;
  retryAfterMs?: number;
  /** Tekst MÓGŁ zostać przyjęty mimo wyniku (limit czasu osascript; Terminal.app: edytor wciąż
   *  pokazywał tekst po wysyłce) — czekamy na UserPromptSubmit, `confirmed` rozstrzygnie. */
  uncertain?: boolean;
  /** Terminal.app: wykonano drugą fazę Entera (`do script " "`) — do promptu doszła spacja na końcu. */
  phase2?: boolean;
}

export interface InputLastSend {
  requestId: string;
  at: number;
  outcome: InputOutcome;
  reason: InputReason | null;
  /** true = UserPromptSubmit w oknie; false = brak w 5 s (sesja z hookami); null = nie da się
   *  potwierdzić (sesja bez hooków) albo jeszcze czekamy (awaiting). */
  confirmed: boolean | null;
  awaiting: boolean;
}

export interface InputStatus {
  ok: true;
  id: string;
  sid: string | null;
  agent: "claude" | "codex" | null;
  phase: string | null;
  phaseSrc: string | null;
  ready: boolean;
  reason: InputReason | null;
  target: InputTarget | null;
  rev: string | null;
  /** verified = ekran sprawdzony faktem hosta; unchecked = Terminal.app (ekran sprawdza dopiero POST). */
  screen: "verified" | "unchecked";
  lastSend?: InputLastSend;
}

/** Sesja widziana przez rdzeń: rekord z hooków TYLKO z dowodem życia, pid, wiersz CLI, transkrypt. */
export interface SessionView {
  rec: SessionRec | null;
  pid: number | null;
  ca: ClaudeAgentInfo | undefined;
  feedFresh: boolean;
  tr: TranscriptInfo | null;
  /** Chwila, z której pochodzi migawka `claude agents` (START udanego przebiegu CLI). Ścieżka bez
   *  hooków wymaga, żeby była późniejsza niż ostatni zapis transkryptu; undefined = nieznana (bez
   *  tej bramki — tylko atrapy w testach; DockCore zawsze ją podaje). */
  feedSnapshotAt?: number | null;
  /** Agent of the hook record even without proof of life (`rec` is null then): a Codex session stays Codex. */
  agent?: "claude" | "codex" | null;
}

export interface ResolvedTarget {
  /** Id wiersza tablicy (p:V:T albo c:<sid>). */
  row: string;
  sid: string | null;
  /** Fakt hosta, gdy sesja siedzi w terminalu hosta (Obsidian / apka). */
  fact: HostTerminalFact | null;
}

export interface InputServiceDeps {
  now?: () => number;
  host: TerminalHost;
  feed(): ClaudeFeed | null;
  procTable(): ProcTable | undefined;
  refreshProcs(): Promise<void>;
  /** Otwarta decyzja w mostku serwera. */
  hasPending(sid: string): boolean;
  /** Multiplayer (experimental): grants for callers `peer`/`peer-answer`; absent = such sends are always refused. */
  peerGrants?: PeerGrantVerifier | null;
  /** Dawne coreReady (bramka rdzenia dla wywołań wewnętrznych) — bez zmian. */
  legacyReady(sid: string, state: string, ca: ClaudeAgentInfo | undefined, tr: TranscriptInfo, ptyPid: number | null, mode: HostSendMode): boolean;
  isLiveDescendant(pid: number, ancestor: number): boolean;
  resolve(target: string): ResolvedTarget | null;
  view(sid: string): SessionView;
  /** Generacja rdzenia: stop() unieważnia trwające wysyłki. */
  generation(): number;
  terminalApp: TerminalAppLike | null;
  /** Flaga ustawień dockTerminalAppSend. */
  terminalAppSend(): boolean;
  audit: InputAudit | null;
  log?: (event: string, fields?: LogFields) => void;
  /** Pauza między odczytami ekranu po wysyłce do Terminal.app (testy: natychmiast). */
  sleep?: (ms: number) => Promise<void>;
  /** Terminal.app: odstęp przed drugą fazą Entera, ms (domyślnie TERMINAL_APP_PHASE2_GAP_MS). */
  terminalAppPhase2GapMs?: number;
  /** Codex sessions: the turn state read from the session file and an open approval question. Absent = Codex is never
   *  typed into (`unsupported`). */
  codex?: { turn(sid: string): CodexTurnState | null; pendingAction?(sid: string): boolean } | null;
  /** Codex confirmation window, ms (default CODEX_CONFIRM_MS; tests shorten it). */
  codexConfirmMs?: number;
  /** Tury sesji dla polecenia `modularos` (znacznik obcej tury, licznik tur). Brak = wspólne `AGENT_TURNS` procesu. */
  turns?: Pick<AgentTurns, "markInput" | "onEvent">;
}

export const INPUT_MIN_INTERVAL_MS = 10_000;
export const INPUT_PER_HOUR = 12;
/** WP-REMOTE Z9: telefon — ≥ 3 s od ostatniej wysyłki DOWOLNEGO nadawcy do sesji i 60/h we własnym kubełku. */
export const REMOTE_MIN_INTERVAL_MS = 3_000;
export const REMOTE_PER_HOUR = 60;
/** Multiplayer callers `peer` / `peer-answer`: at most 1 per 30 s and 30 per hour per session (loop protection). */
export const PEER_INPUT_MIN_INTERVAL_MS = 30_000;
export const PEER_INPUT_PER_HOUR = 30;
export const INPUT_STABLE_MS = 2_000;
export const INPUT_CONFIRM_MS = 5_000;
/** Codex: the new turn has to appear in the session file within this window (the file is polled once a second). Shorter
 *  than the app's limit for the send route, so the result "typed, no new turn" reaches the card (see CODEX_SEND_BUDGET_MS). */
export const CODEX_CONFIRM_MS = 7_000;
const CODEX_CONFIRM_POLL_MS = 500;
/** Who may type into a Codex session: a prompt a person sent with a click (Glauka) and another person's answer pasted
 *  without Enter. The phone and the HTTP route stay refused (`unsupported`). */
export const CODEX_CALLERS: ReadonlySet<InputCaller> = new Set(["commander", "peer-answer"]);
/** prompt z hooka może mieć znacznik odrobinę sprzed sentAt (zegar receivedAt vs nasz). */
const CONFIRM_SKEW_MS = 50;
const CLI_FRESH_MS = 10_000;
/** Migawka CLI musi wystartować co najmniej tyle po ostatnim zapisie transkryptu (bramka bez hooków). */
export const CLI_SNAPSHOT_MARGIN_MS = 250;
/** Terminal.app: maks. długość tekstu (każdy tryb) — stała w @mc/shared (text-rules.ts), tu
 *  re-eksport dla dotychczasowych importów. */
export { TERMINAL_APP_MAX_CHARS };
/** Odczyty ekranu po `do script` (pauzy przed kolejnymi odczytami, ms): pusty edytor = przyjęte. */
const TA_VERIFY_DELAYS_MS = [200, 300, 500, 700];
/** Odstęp przed drugą fazą Entera (po ostatnim odczycie fazy 1), ms; potem świeży odczyt ekranu. */
export const TERMINAL_APP_PHASE2_GAP_MS = 300;
const HOUR_MS = 3_600_000;
/** Wiek migawki ProcTable, powyżej którego bramka pierwszego planu odmawia (jak tableDescendant). */
const PROC_FRESH_MS = 3_000;

type Front = {
  reason?: InputReason; retryAfterMs?: number; target: InputTarget | null; sid: string | null;
  view: SessionView | null; fact: HostTerminalFact | null; tty: string | null; keys: string[];
};

interface PendingConfirm { rid: string; sid: string; sentAt: number; hook: boolean; timer: ReturnType<typeof setTimeout>; codex?: ReturnType<typeof setInterval> }

const emptyCallerStats = () => ({ sent: 0, refused: 0, typedNotSubmitted: 0 });

export class InputService {
  private readonly d: InputServiceDeps;
  private readonly now: () => number;
  private readonly sleep: (ms: number) => Promise<void>;
  private readonly codexConfirmMs: number;
  private open = false;
  private closed = false;
  private readonly held = new Set<string>();
  /** Etap 4: sessions with a send from outside under way (phone, another person, another Mac): sid → count. The
   *  foreign-turn marker is set only after such a send returns, so `/ask` asks this as well. */
  private readonly outsideNow = new Map<string, number>();
  private readonly lastExec = new Map<string, number>();
  private readonly hourly = new Map<string, number[]>();
  /** Kubełek godzinowy nadawcy `remote` (osobny od api/nudge). */
  private readonly hourlyRemote = new Map<string, number[]>();
  /** Multiplayer buckets (`peer`, `peer-answer`): last send and hourly list per caller and session. */
  private readonly lastPeer = new Map<string, number>();
  private readonly hourlyPeer = new Map<string, number[]>();
  private readonly lastSends = new Map<string, InputLastSend>();
  private readonly confirms = new Map<string, PendingConfirm>();
  /** Ostatni UserPromptSubmit per sesja: hook potrafi przyjść, ZANIM osascript/submit hosta
   *  zwróci wynik — uzbrajane potwierdzenie sprawdza go wstecz. */
  private readonly lastPrompt = new Map<string, number>();
  /** SessionStart z source "startup" widziany przez tę instancję demona (sid → chwila startu).
   *  Dowód świeżej sesji dla podpowiedzi `❯ Try "…"`; każdy inny SessionStart (resume, clear,
   *  compact, fork) go kasuje. Sesja zaczęta przed startem demona nie ma wpisu → brak dowodu. */
  private readonly startups = new Map<string, number>();
  private unsubscribe: (() => void) | null = null;
  private readonly counters = {
    sent: 0, refused: 0, typedNotSubmitted: 0, confirmed: 0, unconfirmed: 0, phase2: 0, lastAt: null as number | null,
    byCaller: { api: emptyCallerStats(), board: emptyCallerStats(), commander: emptyCallerStats(), nudge: emptyCallerStats(), retry: emptyCallerStats(), remote: emptyCallerStats(), peer: emptyCallerStats(), "peer-answer": emptyCallerStats(), own: emptyCallerStats() } as Record<InputCaller, ReturnType<typeof emptyCallerStats>>,
  };

  constructor(deps: InputServiceDeps) {
    this.d = deps;
    this.now = deps.now ?? Date.now;
    this.sleep = deps.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)));
    this.codexConfirmMs = deps.codexConfirmMs ?? CODEX_CONFIRM_MS;
  }

  // ── Cykl życia ──────────────────────────────────────────────────────────────

  /** Start rdzenia: subskrypcja magazynu sesji (confirmed) i otwarcie kanału. */
  attach(sessions: SessionStore | undefined): void {
    if (this.closed) return;
    this.unsubscribe?.();
    this.unsubscribe = sessions ? sessions.onChange((_s, info) => {
      const ev = info.event;
      try { (this.d.turns ?? AGENT_TURNS).onEvent(ev as { kind: string; sid?: string; at?: number } | null); } catch { /* tury są dodatkiem */ }
      if (ev && ev.kind === "prompt") this.onPrompt(ev.sid, ev.at);
      else if (ev && ev.kind === "session.start") this.onStart(ev.sid, ev.at, ev.source);
    }) : null;
    this.open = true;
  }

  /** stop() rdzenia: kanał zamknięty (disabled), oczekiwania na confirmed porzucone. */
  detach(): void {
    this.open = false;
    this.unsubscribe?.();
    this.unsubscribe = null;
    for (const c of this.confirms.values()) { clearTimeout(c.timer); if (c.codex) clearInterval(c.codex); }
    this.confirms.clear();
  }

  close(): void {
    this.detach();
    this.closed = true;
  }

  /** Multiplayer (experimental): install the grant verifier after the flow starts (null = refuse peer callers). */
  setPeerGrants(v: PeerGrantVerifier | null): void {
    this.d.peerGrants = v;
  }

  /** Last send to a session with its `confirmed` state (Multiplayer waits for UserPromptSubmit of its own send). */
  lastSendOf(sid: string): InputLastSend | null {
    this.checkCodexConfirms(sid);
    const l = this.lastSends.get(sid);
    return l ? { ...l } : null;
  }

  /** Terminal hosta w trakcie wysyłki (dawne DockCore.sending). */
  busyTerm(termId: string): boolean {
    return this.held.has(`t:${termId}`);
  }

  // ── Wysyłka ─────────────────────────────────────────────────────────────────

  /** Etap 4: a send from outside to this session is under way (`/ask` typed now cannot be told from it). */
  sendingTo(sid: string): boolean {
    return (this.outsideNow.get(sid.toLowerCase()) ?? 0) > 0;
  }

  async send(r: InputRequest): Promise<InputResult> {
    if (!FOREIGN_TURN_CALLERS.has(r.caller)) return this.sendOnce(r);
    // The target's session is known only after resolving; counting by the resolved sid covers the whole send.
    let k: string | null = null;
    try { const res = this.d.resolve(r.target); k = res?.sid ? res.sid.toLowerCase() : null; } catch { k = null; }
    if (k) this.outsideNow.set(k, (this.outsideNow.get(k) ?? 0) + 1);
    try { return await this.sendOnce(r); } finally {
      if (k) { const n = (this.outsideNow.get(k) ?? 1) - 1; if (n > 0) this.outsideNow.set(k, n); else this.outsideNow.delete(k); }
    }
  }

  private async sendOnce(r: InputRequest): Promise<InputResult> {
    const rid = randomUUID();
    if (PEER_CALLERS.has(r.caller) && r.pin) return this.finish(r, rid, { outcome: "refused", reason: "disabled" }, null);
    if (r.pin) return this.sendPinned(r, rid);
    if (r.mode === "nudge" || r.mode === "retry") return this.finish(r, rid, { outcome: "refused", reason: "bad-text" }, null);
    const res = this.d.resolve(r.target);
    if (PEER_CALLERS.has(r.caller)) {
      // Multiplayer: the grant is bound to this session and this exact text, and is spent here (one attempt).
      const g = this.d.peerGrants;
      const ok = !!g && !!res?.sid && typeof r.grant === "string" && typeof r.text === "string"
        && g.consume(r.grant, r.caller as "peer" | "peer-answer" | "own", res.sid, r.text);
      if (!ok) return this.finish(r, rid, { outcome: "refused", reason: "disabled" }, res?.sid ?? null, res?.row ?? null);
    }
    if (!this.open || this.closed) return this.finish(r, rid, { outcome: "refused", reason: "disabled" }, res?.sid ?? null);
    if (!res) return this.finish(r, rid, { outcome: "refused", reason: "unknown-target" }, null);
    const f = this.front(res, r.caller, r.text, r.mode);
    if (f.reason) return this.finish(r, rid, { outcome: "refused", reason: f.reason, ...(f.target ? { target: f.target } : {}), ...(f.retryAfterMs !== undefined ? { retryAfterMs: f.retryAfterMs } : {}) }, f.sid, res.row);
    const sid = f.sid!;
    if (!this.acquire(f.keys)) return this.finish(r, rid, { outcome: "refused", reason: "busy", target: f.target! }, sid, res.row);
    try {
      await this.d.refreshProcs();
      if (!this.open) return this.finish(r, rid, { outcome: "refused", reason: "disabled", target: f.target! }, sid, res.row);
      const back = this.back(sid, f.target!, r.rev, res.row);
      if (back.reason) return this.finish(r, rid, { outcome: "refused", reason: back.reason, target: f.target!, rev: back.rev }, sid, res.row);
      // Another person's answer is pasted into the prompt and never submitted: the human reads it and presses Enter.
      // Terminal.app (`do script`) always sends Enter with the text, so such an answer is never typed there.
      if (f.target === "terminal-app" && r.caller === "peer-answer") {
        return this.finish(r, rid, { outcome: "refused", reason: "unsupported-terminal", target: f.target }, sid, res.row);
      }
      if (f.target === "terminal-app") return await this.viaTerminalApp(r, rid, sid, back.rev, res.row);
      return await this.viaHostApi(r, rid, sid, back.rev, res.row, f.target!);
    } catch {
      return this.finish(r, rid, { outcome: "refused", reason: "error", target: f.target! }, sid, res.row);
    } finally {
      this.release(f.keys);
    }
  }

  /** GET /api/input/<id>: bramki 1–12 na sucho. Bez refreshProcs, osascript i lease. `caller` wybiera limity
   *  (domyślnie `api` jak trasa; furtka telefonu pyta jako `remote`). */
  status(id: string, caller: InputCaller = "api"): InputStatus | null {
    const res = this.d.resolve(id);
    if (!res) return null;
    const v = res.sid ? this.d.view(res.sid) : null;
    const rec = v?.rec ?? null;
    let reason: InputReason | null = null;
    let target: InputTarget | null = null;
    let rev: string | null = null;
    if (!this.open || this.closed) reason = "disabled";
    else {
      const f = this.front(res, caller, null, "line");
      target = f.target;
      if (f.reason) reason = f.reason;
      if (f.sid) {
        const back = this.back(f.sid, f.target ?? "other", undefined, res.row, true);
        rev = back.rev;
        if (!reason && back.reason) reason = back.reason;
      }
    }
    if (res.sid) this.checkCodexConfirms(res.sid);
    const last = res.sid ? this.lastSends.get(res.sid) : undefined;
    return {
      ok: true, id, sid: res.sid, agent: rec?.agent ?? (v?.agent === "codex" ? "codex" : res.fact ? res.fact.provider : (res.sid ? this.agentOfPid(res.sid) : null)),
      phase: rec?.phase ?? null, phaseSrc: rec?.phaseSrc ?? null,
      ready: reason === null, reason, target, rev,
      screen: target === "terminal-app" ? "unchecked" : "verified",
      ...(last ? { lastSend: { ...last } } : {}),
    };
  }

  /** 403 z peer guard (przed InputService) — jedna linia audytu, bez celu. */
  auditRefusal(caller: InputCaller, peer: PeerInfo | null, reason: InputReason, sid: string | null = null, row: string | null = null): void {
    this.counters.refused++;
    this.counters.byCaller[caller].refused++;
    this.counters.lastAt = this.now();
    this.writeAudit({ kind: "send", rid: randomUUID(), caller, peer, sid, row, target: null, mode: null, len: null, outcome: "refused", reason });
  }

  stats(): object {
    const c = this.counters;
    return {
      sent: c.sent, refused: c.refused, typedNotSubmitted: c.typedNotSubmitted, confirmed: c.confirmed, unconfirmed: c.unconfirmed,
      phase2: c.phase2, auditErrors: this.d.audit?.errors ?? 0,
      byCaller: structuredClone(c.byCaller), lastAt: c.lastAt,
      tcc: { terminal: (this.d.terminalApp?.lastTcc ?? null) as TccState | null },
    };
  }

  capabilities(): object {
    return {
      protocol: 1, terminalSend: true, modes: ["line", "commander"], maxLineChars: TERMINAL_LINE_MAX_CHARS,
      maxCommanderChars: COMMANDER_MAX_MESSAGE, terminalApp: this.d.terminalAppSend(), terminalAppMaxChars: TERMINAL_APP_MAX_CHARS, codex: this.d.codex ? "host-terminal" : "unsupported",
      limits: { minIntervalMs: INPUT_MIN_INTERVAL_MS, perHour: INPUT_PER_HOUR }, confirmWindowMs: INPUT_CONFIRM_MS, peerGuard: true,
    };
  }

  // ── Bramki api ──────────────────────────────────────────────────────────────

  /** Bramki 2–8 (cel, Codex, kanał, tekst, flaga, mutex, limity). text=null = na sucho bez reguł tekstu. */
  private front(res: ResolvedTarget, caller: InputCaller, text: string | null, mode: InputMode): Front {
    const out: Front = { target: null, sid: res.sid, view: null, fact: res.fact, tty: null, keys: [] };
    if (!res.sid) return { ...out, reason: "no-session", target: res.fact ? this.hostTarget(res.fact) : null };
    const sid = res.sid;
    const view = this.d.view(sid);
    out.view = view;
    if (this.isCodex(sid, view, res.fact)) {
      const target = res.fact ? this.hostTarget(res.fact) : this.pidTarget(view.pid);
      // Codex: only the terminal of the host, whose screen is checked before typing and before Enter. Terminal.app and
      // other terminals would type blind (their screen rules know only the Claude Code editor).
      if (!this.d.codex || !CODEX_CALLERS.has(caller)) return { ...out, reason: "unsupported", target };
      if (target !== "obsidian" && target !== "app") return { ...out, reason: "unsupported-terminal", target };
    }
    out.target = res.fact ? this.hostTarget(res.fact) : this.pidTarget(view.pid);
    if (out.target === "terminal-app") out.tty = this.ttyOf(view.pid);
    if (out.target !== "obsidian" && out.target !== "app" && out.target !== "terminal-app") return { ...out, reason: "unsupported-terminal" };
    if (out.target === "terminal-app" && !out.tty) return { ...out, reason: "unsupported-terminal" };
    if (text !== null) {
      const bad = this.textReason(text, mode, out.target);
      if (bad) return { ...out, reason: bad };
    }
    if (out.target === "terminal-app" && !this.d.terminalAppSend()) return { ...out, reason: "terminal-app-disabled" };
    out.keys = [`s:${sid}`, res.fact ? `t:${res.fact.termId}` : `y:${out.tty}`];
    if (out.keys.some((k) => this.held.has(k))) return { ...out, reason: "busy" };
    const limit = this.limitReason(caller, sid);
    if (limit) return { ...out, reason: "rate-limited", retryAfterMs: limit };
    return out;
  }

  /** Bramki 10–12: stan sesji, rev, własność terminala. pre=false: po wpisaniu tekstu (host) —
   *  bez faktów, które zmienia samo wpisanie (editorEmpty, sending). dry: bez osascript. */
  private back(sid: string, target: InputTarget, wantRev: string | undefined, row: string, dry = false, pre = true): { reason?: InputReason; rev: string } {
    const view = this.d.view(sid);
    const fact = target === "obsidian" || target === "app" ? this.factOf(row, sid) : null;
    const rev = this.revOf(view, fact);
    const state = this.stateReason(sid, view);
    if (state) return { reason: state, rev };
    if (wantRev !== undefined && wantRev !== rev) return { reason: "rev-mismatch", rev };
    if (target === "terminal-app") {
      if (dry) {
        const fg = this.foreground(sid, view, this.ttyOf(view.pid));
        return fg ? { reason: fg, rev } : { rev };
      }
      return { rev };
    }
    if (!fact) return { reason: "not-ready", rev };
    const pid = view.rec?.phaseSrc === "hook" ? view.pid : view.ca?.pid ?? view.pid;
    if (!pid || fact.ptyPid === null || !this.d.isLiveDescendant(pid, fact.ptyPid) || !fact.stdinWritable
      || fact.tracker?.status === "working") return { reason: "not-ready", rev };
    if (pre && (fact.sending || (dry && this.busyTerm(fact.termId)))) return { reason: "not-ready", rev };
    if (pre && !fact.editorEmpty) return { reason: "draft", rev };
    return { rev };
  }

  /** Bramka 10: sesja z hookami — stan reduktora; bez hooków — dzisiejszy coreReady bez części PTY. */
  private stateReason(sid: string, view: SessionView): InputReason | null {
    const rec = view.rec;
    const now = this.now();
    if (rec?.phaseSrc === "restored") return "restored";
    if (this.isCodex(sid, view, null)) return this.codexState(sid, view);
    if (rec && rec.phaseSrc === "hook") {
      if (rec.phase !== "idle" && rec.phase !== "waiting") return "not-idle";
      if (rec.pending.length || this.d.hasPending(sid)) return "pending";
      if (now - (rec.lastHookAt ?? rec.lastEventAt) < INPUT_STABLE_MS) return "unstable";
      return null;
    }
    const ca = view.ca;
    if (!view.feedFresh || !ca) return "stale-cli";
    if (ca.kind !== "interactive" || ca.status !== "idle" || ca.state === "working" || ca.state === "blocked" || !ca.pid) return "not-idle";
    if (rec?.pending.length || this.d.hasPending(sid)) return "pending";
    if (!view.tr) return "not-ready";
    if (now - view.tr.mtime < INPUT_STABLE_MS) return "unstable";
    // Status CLI sprzed ostatniego zapisu transkryptu nie mówi nic o tym, co stało się po nim
    // (np. człowiek wysłał prompt, model myśli bez zapisów, a CLI ma jeszcze „idle"): czekamy na
    // migawkę, która wystartowała po tym zapisie (≤ jeden cykl CLI, 2 s).
    if (view.feedSnapshotAt !== undefined && (view.feedSnapshotAt ?? 0) < view.tr.mtime + CLI_SNAPSHOT_MARGIN_MS) return "unstable";
    return null;
  }

  /** Codex: idle only on two pieces of evidence, the record (hooks or the session file) and the session file itself read
   *  to its end with the last turn closed; a session that is asking for approval or changed in the last 2 s waits. A key
   *  pressed while Codex works steers the running turn, so anything not proven idle is refused. */
  private codexState(sid: string, view: SessionView): InputReason | null {
    const rec = view.rec;
    if (!rec || rec.agent !== "codex" || (rec.phaseSrc !== "hook" && rec.phaseSrc !== "rollout")) return "not-ready";
    if (rec.phase === "waiting" || rec.phase === "blocked" || rec.pending.length || this.d.hasPending(sid)) return "pending";
    if (rec.phase !== "idle") return "not-idle";
    const turn = this.d.codex?.turn(sid) ?? null;
    if (!turn) return "not-ready";
    if (turn.open) return "not-idle";
    if (this.d.codex?.pendingAction?.(sid)) return "pending";
    const last = Math.max(turn.mtimeMs, turn.endedAt, rec.lastHookAt ?? rec.lastEventAt);
    if (this.now() - last < INPUT_STABLE_MS) return "unstable";
    return null;
  }

  /** rev dla klienta: rewizja rekordu z hooków, stan transkryptu i rewizja wejścia użytkownika
   *  (klawisz w terminalu hosta celowo go unieważnia). */
  private revOf(view: SessionView, fact: HostTerminalFact | null): string {
    return `${view.rec?.rev ?? 0}-${view.tr ? Math.round(view.tr.mtime) : 0}-${fact?.inputRev ?? 0}`;
  }

  private textReason(text: unknown, mode: InputMode, target: InputTarget): InputReason | null {
    if (typeof text !== "string") return "bad-text";
    let bad: InputReason | null = "bad-text";
    if (mode === "line") {
      if (/[\r\n]/.test(text)) return "multiline-unsupported";
      bad = validTerminalLine(text) ? null : "bad-text";
    } else if (mode === "commander") {
      if (!validCommanderPrompt(text)) return "bad-text";
      if (target === "terminal-app" && /\n/.test(text)) return "multiline-unsupported";
      // Terminal.app: żadnych znaków sterujących ani niewidocznych (tab, C1, U+2028, bidi).
      bad = target === "terminal-app" && TERMINAL_UNSAFE_CHARS.test(text) ? "bad-text" : null;
    }
    if (bad) return bad;
    if (target === "terminal-app" && text.length > TERMINAL_APP_MAX_CHARS) return "too-long";
    return null;
  }

  /** Limity na sesję. api: ≥10 s od ostatniej wysyłki DOWOLNEGO callera do tej sesji i 12/h
   *  (wspólny kubełek z nudge); nudge: 12/h; retry i commander: bez limitów (kliknięcia człowieka
   *  z własnymi zabezpieczeniami). Zwraca retryAfterMs albo null. */
  private limitReason(caller: InputCaller, sid: string): number | null {
    const now = this.now();
    if (caller === "peer" || caller === "peer-answer") {
      const key = `${caller}:${sid}`;
      const last = this.lastPeer.get(key);
      if (last !== undefined && now - last < PEER_INPUT_MIN_INTERVAL_MS) return last + PEER_INPUT_MIN_INTERVAL_MS - now;
      const list = (this.hourlyPeer.get(key) ?? []).filter((t) => now - t < HOUR_MS);
      this.hourlyPeer.set(key, list);
      if (list.length >= PEER_INPUT_PER_HOUR) return list[0] + HOUR_MS - now;
      return null;
    }
    // Multiplayer `own` (stage 1c): the owner from another Mac of theirs — the phone's bucket (≥ 3 s after any send to
    // the session, 60/h shared with the phone), plus the one-time grant checked in send().
    if (caller === "remote" || caller === "own") {
      const last = this.lastExec.get(sid);
      if (last !== undefined && now - last < REMOTE_MIN_INTERVAL_MS) return last + REMOTE_MIN_INTERVAL_MS - now;
      const list = (this.hourlyRemote.get(sid) ?? []).filter((t) => now - t < HOUR_MS);
      this.hourlyRemote.set(sid, list);
      if (list.length >= REMOTE_PER_HOUR) return list[0] + HOUR_MS - now;
      return null;
    }
    if (caller === "api") {
      const last = this.lastExec.get(sid);
      if (last !== undefined && now - last < INPUT_MIN_INTERVAL_MS) return last + INPUT_MIN_INTERVAL_MS - now;
    }
    if (caller === "api" || caller === "nudge") {
      const list = (this.hourly.get(sid) ?? []).filter((t) => now - t < HOUR_MS);
      this.hourly.set(sid, list);
      if (list.length >= INPUT_PER_HOUR) return list[0] + HOUR_MS - now;
    }
    return null;
  }

  private recordExec(caller: InputCaller, sid: string): void {
    const now = this.now();
    this.lastExec.set(sid, now);
    if (caller === "peer" || caller === "peer-answer") {
      const key = `${caller}:${sid}`;
      this.lastPeer.set(key, now);
      const list = this.hourlyPeer.get(key) ?? [];
      list.push(now);
      this.hourlyPeer.set(key, list);
    } else if (caller === "remote" || caller === "own") {
      const list = this.hourlyRemote.get(sid) ?? [];
      list.push(now);
      this.hourlyRemote.set(sid, list);
    } else if (caller === "api" || caller === "nudge") {
      const list = this.hourly.get(sid) ?? [];
      list.push(now);
      this.hourly.set(sid, list);
    }
  }

  // ── Wykonanie ───────────────────────────────────────────────────────────────

  /** Wywołania wewnętrzne: dzisiejsza ścieżka DockCore.send (bramka legacyReady) 1:1. */
  private async sendPinned(r: InputRequest, rid: string): Promise<InputResult> {
    const { termId, state } = r.pin!;
    const sid = r.target.startsWith("c:") ? r.target.slice(2) : r.target;
    const mode = r.mode as HostSendMode;
    const fact0 = this.d.host.terminal(termId);
    const target: InputTarget = fact0 ? this.hostTarget(fact0) : "other";
    const refuse = (reason: InputReason, extra: Partial<InputResult> = {}) =>
      this.finish(r, rid, { outcome: "refused", reason, target, ...extra }, sid, null, termId);
    if (!this.open || this.closed) return refuse("disabled");
    if (this.busyTerm(termId) || this.held.has(`s:${sid}`)) return refuse("busy");
    const source = this.d.feed();
    const initial = dedupeClaudeAgents(source?.list() ?? []).get(sid);
    if (!source || !initial?.pid) return refuse("not-ready");
    const fact = this.d.host.terminal(termId);
    if (!fact || fact.ptyPid === null) return refuse("not-ready");
    if (mode !== "nudge" && mode !== "retry" && mode !== "commander") return refuse("bad-text");
    if (!validVerifiedText(r.text, mode)) return refuse("bad-text");
    const limit = this.limitReason(r.caller, sid);
    if (limit !== null) return refuse("rate-limited", { retryAfterMs: limit });
    const keys = [`s:${sid}`, `t:${termId}`];
    if (!this.acquire(keys)) return refuse("busy");
    const generation = this.d.generation();
    const inputRev = fact.inputRev;
    const ptyPid = fact.ptyPid;
    try {
      const gate = () => {
        if (generation !== this.d.generation() || source !== this.d.feed()) return false;
        const current = dedupeClaudeAgents(source.list()).get(sid);
        if (!current || current.pid !== initial.pid || current.cwd !== initial.cwd) return false;
        const f = this.d.host.terminal(termId);
        if (!f || f.inputRev !== inputRev || f.ptyPid !== ptyPid) return false;
        const transcript = source.transcript(current);
        return !!transcript && this.d.legacyReady(sid, state, current, transcript, ptyPid, mode);
      };
      const { at, ...res } = await this.viaHost({ termId, text: r.text, mode, inputRev, ptyPid, caller: r.caller, sid, pre: gate, post: gate });
      return this.finish(r, rid, { ...res, target }, sid, null, termId, at);
    } finally {
      this.release(keys);
    }
  }

  /** api → terminal hosta: bramki 10–12 przed wpisaniem i (bez faktów zmienianych wpisaniem) przed Enterem. */
  private async viaHostApi(r: InputRequest, rid: string, sid: string, rev: string, row: string, target: InputTarget): Promise<InputResult> {
    const fact = this.factOf(row, sid);
    if (!fact || fact.ptyPid === null) return this.finish(r, rid, { outcome: "refused", reason: "not-ready", target, rev }, sid, row);
    const generation = this.d.generation();
    const inputRev = fact.inputRev;
    const ptyPid = fact.ptyPid;
    const termId = fact.termId;
    const gate = (pre: boolean) => () => {
      if (generation !== this.d.generation()) return false;
      const f = this.d.host.terminal(termId);
      if (!f || f.inputRev !== inputRev || f.ptyPid !== ptyPid) return false;
      const b = this.back(sid, target, rev, row, false, pre);
      return !b.reason;
    };
    // sendAtVerifiedPrompt ma limit 40 znaków (nudge) — tryb line idzie do hosta jako wklejka commander.
    const codex = this.isCodex(sid, this.d.view(sid), fact);
    const { at, ...res } = await this.viaHost({ termId, text: r.text, mode: "commander", inputRev, ptyPid, caller: r.caller, sid, pre: gate(true), post: gate(false),
      submit: r.caller !== "peer-answer", ...(codex ? { agent: "codex" as const } : {}) });
    return this.finish(r, rid, { ...res, target, rev }, sid, row, termId, at);
  }

  /** Dwufazowa wysyłka do hosta: bramka → typeText → bramka → submit. Odmowa po wpisaniu =
   *  typed-not-submitted (tekst zostaje w edytorze, zwalniamy tylko blokadę hosta). `submit: false` (odpowiedź drugiej
   *  osoby, caller `peer-answer`): tylko wklejka, bez Entera — typed-not-submitted z powodem `paste-only`. */
  private async viaHost(c: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; caller: InputCaller; sid: string; pre: () => boolean; post: () => boolean; submit?: boolean; agent?: "codex" }): Promise<Pick<InputResult, "outcome" | "reason"> & { at?: number }> {
    let token: string | null = null;
    try {
      await this.d.refreshProcs();
      if (!c.pre()) return { outcome: "refused", reason: "not-ready" };
      const typed = await this.d.host.typeText({ termId: c.termId, text: c.text, mode: c.mode, inputRev: c.inputRev, ptyPid: c.ptyPid, ...(c.agent ? { agent: c.agent } : {}) });
      if (!typed.ok) return { outcome: "refused", reason: `host-${typed.reason}` };
      token = typed.token;
      this.recordExec(c.caller, c.sid);
      await this.d.refreshProcs();
      if (!c.post()) return { outcome: "typed-not-submitted", reason: "changed" };
      if (c.submit === false) return { outcome: "typed-not-submitted", reason: "paste-only" };
      const t = token;
      token = null;
      // Chwila Enteru: od niej liczy się okno `confirmed` (hook może wyprzedzić odpowiedź hosta).
      const at = this.now();
      const sent = await this.d.host.submit(c.termId, t);
      if (!sent.ok) return { outcome: "typed-not-submitted", reason: sent.reason ? `host-${sent.reason}` : "changed" };
      return { outcome: "sent", at };
    } catch {
      return token ? { outcome: "typed-not-submitted", reason: "error" } : { outcome: "refused", reason: "error" };
    } finally {
      if (token) { try { this.d.host.release(c.termId, token); } catch {} }
    }
  }

  /** api → Terminal.app: pierwszy plan tty, pusty edytor na ekranie, ponownie bramki 10–11,
   *  potem `do script` z porównaniem ekranu (i okna) w skrypcie. do script daje Enter razem z
   *  tekstem, ale TUI może wziąć dłuższy kawałek za wklejkę i połknąć Enter — dlatego po wysyłce
   *  ekran jest czytany ponownie, a gdy edytor pokazuje DOKŁADNIE nasz tekst, idzie jedna druga
   *  faza Entera (secondEnter). Szkic, który nie zszedł, = typed-not-submitted. */
  private async viaTerminalApp(r: InputRequest, rid: string, sid: string, rev: string, row: string): Promise<InputResult> {
    const ta = this.d.terminalApp;
    const base = { target: "terminal-app" as const, rev };
    const refuse = (reason: InputReason, extra: Partial<InputResult> = {}) => this.finish(r, rid, { outcome: "refused", reason, ...base, ...extra }, sid, row);
    if (!ta) return refuse("unsupported-terminal");
    const view = this.d.view(sid);
    const tty = this.ttyOf(view.pid);
    if (!tty) return refuse("not-foreground");
    const fg = this.foreground(sid, view, tty);
    if (fg) return refuse(fg);
    const read = await ta.readTab(tty);
    if (!read.ok) return refuse(this.taReason(read.error));
    if (!screenHasEmptyPrompt(read.lines, { freshSessionHint: this.freshSession(sid, view) })) return refuse("draft");
    const again = this.back(sid, "terminal-app", rev, row);
    if (again.reason) return refuse(again.reason);
    if (!this.open) return refuse("disabled");
    // Karta przypięta oknem z odczytu: obie fazy idą do tej samej karty (window id + tty).
    const pin = read.windowId;
    // Chwila wysyłki: od niej liczy się okno `confirmed` (hook może wyprzedzić powrót osascript).
    const at = this.now();
    const sent = await ta.sendToTab(tty, r.text, read.raw, pin);
    if (sent === "sent") {
      this.recordExec(r.caller, sid);
      // `do script` dostarczył tekst+CR, ale Claude mógł go wziąć za wklejkę (Enter połknięty albo
      // zamieniony na nową linię): edytor, który po wysyłce wciąż pokazuje tekst, = druga faza albo
      // typed-not-submitted (z oczekiwaniem na UserPromptSubmit, gdyby TUI przyjął go jednak później).
      const after = await this.screenAfterSend(ta, tty);
      if (after.state !== "draft") return this.finish(r, rid, { outcome: "sent", ...base }, sid, row, null, at);
      if (!screenEditorShows(after.lines, r.text)) {
        // Cudzy / zmieniony tekst w edytorze (albo nowa linia z wklejki) — bez drugiego Entera.
        return this.finish(r, rid, { outcome: "typed-not-submitted", reason: "not-submitted", uncertain: true, ...base }, sid, row, null, at);
      }
      const p2 = await this.secondEnter(ta, sid, row, rev, tty, pin, r.text, at);
      // UserPromptSubmit między fazami: hook dowodzi, że prompt zszedł w fazie 1 (bez drugiego Entera).
      if (p2.outcome === "sent" && p2.viaHook) return this.finish(r, rid, { outcome: "sent", ...base }, sid, row, null, at);
      if (p2.outcome === "sent") return this.finish(r, rid, { outcome: "sent", phase2: true, ...base }, sid, row, null, p2.at);
      return this.finish(r, rid, { outcome: "typed-not-submitted", reason: p2.reason, uncertain: true, ...base, ...(p2.used ? { phase2: true } : {}) },
        sid, row, null, p2.used ? p2.at : at);
    }
    if (sent === "bad-text") return refuse("bad-text");
    if (sent === "timeout") {
      // Tekst mógł dojść: liczymy jak wysyłkę i czekamy na UserPromptSubmit.
      this.recordExec(r.caller, sid);
      return this.finish(r, rid, { outcome: "refused", reason: "osascript-timeout", uncertain: true, ...base }, sid, row, null, at);
    }
    return refuse(sent === "changed" ? "changed" : this.taReason(sent));
  }

  /** Po wysyłce: kilka odczytów ekranu. empty = któryś pokazał pusty edytor (przyjęte); draft = ostatni
   *  pokazuje szkic w ramce edytora (lines = ten ekran); unknown = ekran nieczytelny / bez ramki
   *  edytora — nie wiemy (wynik „sent", confirmed rozstrzygnie). */
  private async screenAfterSend(ta: TerminalAppLike, tty: string): Promise<{ state: "empty" | "draft" | "unknown"; lines: string[] }> {
    let last: { state: "empty" | "draft" | "unknown"; lines: string[] } = { state: "unknown", lines: [] };
    for (const ms of TA_VERIFY_DELAYS_MS) {
      await this.sleep(ms);
      const read = await ta.readTab(tty);
      last = read.ok ? { state: screenPromptState(read.lines), lines: read.lines } : { state: "unknown", lines: [] };
      if (last.state === "empty") return last;
    }
    return last;
  }

  /** Druga faza Entera (E2E 19.10, Claude Code 2.1.303): osobny Enter (`do script ""`) wysyła stojący
   *  w edytorze tekst, ale po wklejce pierwszy zwykle ginie — stąd do TERMINAL_APP_PHASE2_MAX_ENTERS
   *  prób. Przed KAŻDYM Enterem: brak UserPromptSubmit tej sesji od chwili fazy 1 (sesja bez hooków —
   *  tylko ekran), po odstępie świeży odczyt tej samej karty (to samo okno) pokazuje w edytorze
   *  DOKŁADNIE nasz tekst, a bramki pierwszego planu, stanu i rev przechodzą jak przed fazą 1. Po
   *  Enterze ekran oceniany jak po fazie 1: pusty edytor albo ekran bez ramki → sent (confirmed
   *  rozstrzygnie); nasz tekst dalej w edytorze → kolejna próba; cudzy tekst → typed-not-submitted.
   *  UserPromptSubmit przed pierwszym Enterem → viaHook (prompt zszedł w fazie 1). used = któryś
   *  `do script` wykonany (albo mógł dojść — limit czasu). */
  private async secondEnter(ta: TerminalAppLike, sid: string, row: string, rev: string, tty: string, pin: number | undefined, text: string, sentAt: number):
    Promise<{ outcome: "sent"; at: number; viaHook?: true } | { outcome: "typed-not-submitted"; reason: InputReason; used: boolean; at: number }> {
    let used = false;
    let at = sentAt;
    const stop = (reason: InputReason = "not-submitted") => ({ outcome: "typed-not-submitted" as const, reason, used, at });
    const sent = () => (used ? { outcome: "sent" as const, at } : { outcome: "sent" as const, at: sentAt, viaHook: true as const });
    for (let attempt = 0; attempt < TERMINAL_APP_PHASE2_MAX_ENTERS; attempt++) {
      if (this.promptSince(sid, sentAt)) return sent();
      if (attempt === 0) await this.sleep(this.d.terminalAppPhase2GapMs ?? TERMINAL_APP_PHASE2_GAP_MS);
      if (this.promptSince(sid, sentAt)) return sent();
      if (!this.open) return stop();
      const read: ReadTabResult = await ta.readTab(tty);
      if (!read.ok) return stop();
      if (pin !== undefined && read.windowId !== pin) return stop("changed");
      if (!screenEditorShows(read.lines, text)) {
        // Po naszym Enterze edytor bez naszego tekstu = przyjęte (pusty / bez ramki) albo cudzy tekst.
        if (used && screenPromptState(read.lines) !== "draft") return sent();
        return stop();
      }
      // Świeża migawka ProcTable (bramka pierwszego planu ≤ 3 s) — błąd = nie ryzykujemy Entera.
      try { await this.d.refreshProcs(); } catch { return stop("changed"); }
      const view = this.d.view(sid);
      if (this.ttyOf(view.pid) !== tty || this.foreground(sid, view, tty)) return stop("changed");
      if (this.promptSince(sid, sentAt)) return sent();
      if (this.back(sid, "terminal-app", rev, row).reason) return stop("changed");
      if (!this.open) return stop();
      const enterAt = this.now();
      const res = await ta.sendToTab(tty, TERMINAL_APP_SUBMIT_TEXT, read.raw, pin);
      if (res === "timeout") { if (!used) this.counters.phase2++; used = true; at = enterAt; return stop("osascript-timeout"); }
      if (res !== "sent") return stop(res === "changed" ? "changed" : this.taReason(res));
      if (!used) this.counters.phase2++;
      used = true;
      at = enterAt;
      const after = await this.screenAfterSend(ta, tty);
      if (after.state !== "draft") return sent();
    }
    return stop();
  }

  /** UserPromptSubmit tej sesji od chwili `since` (hook z SessionStore; zegar hooka z tolerancją). */
  private promptSince(sid: string, since: number): boolean {
    const seen = this.lastPrompt.get(sid);
    if (seen !== undefined && seen >= since - CONFIRM_SKEW_MS) return true;
    const turn = this.d.view(sid).rec?.turnStartedAt;
    return typeof turn === "number" && turn >= since - CONFIRM_SKEW_MS;
  }

  /** Sesja bez żadnego promptu — tylko wtedy podpowiedź `❯ Try "…"` w pustym edytorze Terminal.app
   *  (bez atrybutów: tekstowo jak szkic) liczy się jako pusty edytor. Dowód (najtańszy wiarygodny):
   *  SessionStart "startup" bieżącego życia rekordu widziany przez tę instancję demona, rekord z hooków
   *  bez tury (turnStartedAt i lastStop puste) i bez UserPromptSubmit widzianego przez InputService
   *  ORAZ transkrypt bez rozmowy (pliku jeszcze nie ma albo nie ma w nim promptu użytkownika ani
   *  odpowiedzi). Sam brak transkryptu nie jest dowodem (feed niedostępny, inny cwd) — stąd wymóg
   *  SessionStart. Sesja bez hooków / zaczęta przed demonem / resume / odtworzona z dysku → false. */
  private freshSession(sid: string, view: SessionView): boolean {
    const rec = view.rec;
    if (!rec || rec.phaseSrc !== "hook") return false;
    if (this.startups.get(sid) !== rec.startedAt) return false;
    if (rec.turnStartedAt !== null || rec.lastStop !== null || this.lastPrompt.has(sid)) return false;
    const tr = view.tr;
    return !tr || (!tr.firstUser && !tr.lastUser && tr.lastUserAt === null && tr.turns === 0 && !tr.lastAssistant && tr.lastEvent === null);
  }

  private taReason(e: string): InputReason {
    return e === "notfound" || e === "not-running" ? "no-tab" : e === "tcc" ? "tcc" : e === "timeout" ? "osascript-timeout" : "osascript";
  }

  /** pid sesji w grupie pierwszoplanowej swojego tty („+" w stat ps) — na ŚWIEŻEJ, udanej migawce
   *  (jak tableDescendant: fail-closed po 3 s albo po błędzie `ps`, bo tabela trzyma wtedy starą
   *  migawkę) i tylko, gdy pid naprawdę niesie ten sid: --session-id w argv (ProcTable), proc.sync
   *  w rekordzie hooków albo świeży wiersz `claude agents`. */
  private foreground(sid: string, view: SessionView, tty: string | null): InputReason | null {
    const t = this.d.procTable();
    const pid = view.pid;
    if (!t || !t.ok || this.now() - t.updatedAt > PROC_FRESH_MS || !pid || !tty) return "not-foreground";
    const owns = t.pidOf(sid) === pid || view.rec?.pid === pid || (view.feedFresh && view.ca?.sessionId === sid && view.ca.pid === pid);
    const p = t.get(pid);
    if (!owns || !p || !p.stat.includes("+") || `/dev/${p.tty}` !== tty) return "not-foreground";
    return null;
  }

  // ── Wynik, audyt, confirmed ─────────────────────────────────────────────────

  private finish(r: InputRequest, rid: string, res: Omit<InputResult, "requestId">, sid: string | null, row: string | null = null, termId: string | null = null, sentAt?: number): InputResult {
    const out: InputResult = { ...res, requestId: rid };
    const now = this.now();
    const c = this.counters;
    c.lastAt = now;
    const by = c.byCaller[r.caller] ?? c.byCaller.api;
    if (out.outcome === "sent") { c.sent++; by.sent++; }
    else if (out.outcome === "typed-not-submitted") { c.typedNotSubmitted++; by.typedNotSubmitted++; }
    else { c.refused++; by.refused++; }
    const executed = out.outcome !== "refused" || out.uncertain === true;
    if (sid && executed && FOREIGN_TURN_CALLERS.has(r.caller)) {
      (this.d.turns ?? AGENT_TURNS).markInput(sid, sentAt ?? now);
    }
    if (sid && executed) {
      const v = this.d.view(sid);
      const rec = v.rec;
      const codex = !!this.d.codex && this.isCodex(sid, v, null);
      // Codex: the session file is the evidence, so no new turn in the window = not confirmed (false), as with hooks.
      const hook = rec?.phaseSrc === "hook" || codex;
      const awaiting = out.outcome === "sent" || out.uncertain === true;
      this.lastSends.set(sid, { requestId: rid, at: now, outcome: out.outcome, reason: out.reason ?? null, confirmed: null, awaiting });
      if (awaiting) this.armConfirm(rid, sid, sentAt ?? now, hook, codex);
    }
    this.writeAudit({
      kind: "send", rid, caller: r.caller, peer: r.peer ?? null, sid, row, ...(termId ? { term: termId } : {}),
      target: out.target ?? null, mode: r.mode, len: typeof r.text === "string" ? r.text.length : null,
      outcome: out.outcome, reason: out.reason ?? null, ...(out.uncertain ? { uncertain: true } : {}), ...(out.phase2 ? { phase2: true } : {}),
    });
    return out;
  }

  private armConfirm(rid: string, sid: string, sentAt: number, hook: boolean, codex = false): void {
    const remaining = Math.max(0, sentAt + (codex ? this.codexConfirmMs : INPUT_CONFIRM_MS) - this.now());
    const timer = setTimeout(() => { this.checkCodexConfirms(sid); this.settleConfirm(rid, hook ? false : null); }, remaining);
    timer.unref?.();
    const poll = codex ? setInterval(() => this.checkCodexConfirms(sid), CODEX_CONFIRM_POLL_MS) : undefined;
    poll?.unref?.();
    this.confirms.set(rid, { rid, sid, sentAt, hook, timer, ...(poll ? { codex: poll } : {}) });
    if (codex) this.checkCodexConfirms(sid);
    // UserPromptSubmit, który przyszedł, zanim osascript / submit hosta zwrócił wynik.
    const seen = this.lastPrompt.get(sid);
    if (seen !== undefined && seen >= sentAt - CONFIRM_SKEW_MS && seen <= sentAt + INPUT_CONFIRM_MS) this.settleConfirm(rid, true);
  }

  private onStart(sid: string, at: number, source: string): void {
    this.startups.delete(sid);
    if (source !== "startup") return;
    this.startups.set(sid, at);
    if (this.startups.size > 512) this.startups.delete(this.startups.keys().next().value!);
  }

  private onPrompt(sid: string, at: number): void {
    if (at > (this.lastPrompt.get(sid) ?? -Infinity)) this.lastPrompt.set(sid, at);
    if (this.lastPrompt.size > 512) this.lastPrompt.delete(this.lastPrompt.keys().next().value!);
    for (const c of [...this.confirms.values()]) {
      if (c.sid === sid && at >= c.sentAt - CONFIRM_SKEW_MS && at <= c.sentAt + (c.codex ? this.codexConfirmMs : INPUT_CONFIRM_MS)) this.settleConfirm(c.rid, true);
    }
  }

  /** Codex: a turn that started in the session file after the send (and within the window) confirms it. */
  private checkCodexConfirms(sid: string): void {
    if (!this.d.codex) return;
    for (const c of [...this.confirms.values()]) {
      if (c.sid !== sid || !c.codex) continue;
      const turn = this.d.codex.turn(sid);
      if (turn && turn.startedAt >= c.sentAt - CONFIRM_SKEW_MS && turn.startedAt <= c.sentAt + this.codexConfirmMs) this.settleConfirm(c.rid, true);
    }
  }

  private settleConfirm(rid: string, confirmed: boolean | null): void {
    const c = this.confirms.get(rid);
    if (!c) return;
    clearTimeout(c.timer);
    if (c.codex) clearInterval(c.codex);
    this.confirms.delete(rid);
    if (confirmed === true) this.counters.confirmed++;
    else if (confirmed === false) this.counters.unconfirmed++;
    const last = this.lastSends.get(c.sid);
    if (last && last.requestId === rid) this.lastSends.set(c.sid, { ...last, confirmed, awaiting: false });
    this.writeAudit({ kind: "confirm", rid, sid: c.sid, confirmed, ms: this.now() - c.sentAt });
  }

  private writeAudit(rec: Record<string, unknown>): void {
    const audit = this.d.audit;
    if (!audit) return;
    const peer = rec.peer as PeerInfo | null | undefined;
    // WP-REMOTE: wysyłka z telefonu niesie id urządzenia (`peer.device`), nigdy treść.
    const clean = { ...rec, ...(rec.kind === "send" ? { peer: peer ? { kind: peer.kind, pid: peer.pid, agentSid: peer.agentSid ?? null,
      ...(peer.remote ? { device: peer.remote.device } : {}) } : null } : {}) };
    audit.write({ v: 1, ts: this.now(), ...clean });
  }

  // ── Pomocnicze ──────────────────────────────────────────────────────────────

  private acquire(keys: string[]): boolean {
    if (keys.some((k) => this.held.has(k))) return false;
    for (const k of keys) this.held.add(k);
    return true;
  }

  private release(keys: string[]): void {
    for (const k of keys) this.held.delete(k);
  }

  private hostTarget(fact: HostTerminalFact): InputTarget {
    return fact.termId.startsWith("app:") ? "app" : "obsidian";
  }

  private pidTarget(pid: number | null): InputTarget {
    if (!pid) return "other";
    const app = this.d.procTable()?.hostOf(pid).app;
    return app === "terminal" ? "terminal-app" : app === "iterm" ? "iterm" : "other";
  }

  private ttyOf(pid: number | null): string | null {
    const t = pid ? this.d.procTable()?.get(pid)?.tty : null;
    return t ? `/dev/${t}` : null;
  }

  private isCodex(sid: string, view: SessionView, fact: HostTerminalFact | null): boolean {
    return view.rec?.agent === "codex" || view.agent === "codex" || fact?.provider === "codex" || this.agentOfPid(sid) === "codex";
  }

  private agentOfPid(sid: string): "claude" | "codex" | null {
    const t = this.d.procTable();
    const pid = t?.pidOf(sid);
    if (!t || !pid) return null;
    return t.agentSessions().find((a) => a.pid === pid)?.agent ?? null;
  }

  /** Fakt hosta wiersza (p:V:T) albo terminala związanego z sesją (c:<sid>) — teraz, nie z chwili POST. */
  private factOf(row: string, sid: string): HostTerminalFact | null {
    const res = this.d.resolve(row);
    return res && res.sid === sid ? res.fact : null;
  }
}

// ── Audyt ─────────────────────────────────────────────────────────────────────

export interface InputAuditOptions {
  log?: (event: string, fields?: LogFields) => void;
}

/** Dopisywanie linii JSONL do <dir>/input-YYYY-MM.jsonl (miesiąc UTC z `ts`). Katalog 0700 (nie
 *  symlink), plik 0600; kolejka obietnic; błąd zapisu = log klasy + licznik, wysyłka idzie dalej. */
export class InputAudit {
  errors = 0;
  private queue: Promise<void> = Promise.resolve();
  private dirReady: Promise<void> | null = null;
  private readonly chmodded = new Set<string>();
  private readonly log: NonNullable<InputAuditOptions["log"]>;

  constructor(readonly dir: string, opts: InputAuditOptions = {}) {
    this.log = opts.log ?? (() => undefined);
  }

  static fileFor(dir: string, ts: number): string {
    const d = new Date(ts);
    return join(dir, `input-${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}.jsonl`);
  }

  write(rec: { ts: number } & Record<string, unknown>): void {
    let line: string;
    try { line = JSON.stringify(rec) + "\n"; } catch { this.fail("json"); return; }
    const file = InputAudit.fileFor(this.dir, rec.ts);
    this.queue = this.queue.then(async () => {
      try {
        await this.ensureDir();
        await appendFile(file, line, { mode: 0o600 });
        if (!this.chmodded.has(file)) { await chmod(file, 0o600); this.chmodded.add(file); }
      } catch (e) {
        this.fail((e as { code?: string })?.code ?? "write");
      }
    });
  }

  flush(): Promise<void> { return this.queue; }

  private ensureDir(): Promise<void> {
    this.dirReady ??= (async () => {
      await mkdir(this.dir, { recursive: true, mode: 0o700 });
      const st = await lstat(this.dir);
      if (st.isSymbolicLink() || !st.isDirectory()) throw Object.assign(new Error("audit dir"), { code: "ESYMLINK" });
      if ((st.mode & 0o077) !== 0) await chmod(this.dir, 0o700);
    })().catch((e) => { this.dirReady = null; throw e; });
    return this.dirReady;
  }

  private fail(code: string): void {
    this.errors++;
    this.log("audit.write-failed", { code: /^[A-Z0-9_]{1,32}$/.test(code) ? code : "other" });
  }
}
