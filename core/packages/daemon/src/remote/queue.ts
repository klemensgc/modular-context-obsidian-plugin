/** WP-REMOTE (plan §8.5, decyzja 10): kolejka promptów z telefonu, wyłącznie w pamięci usługi.
 *
 *  `prompt` (tekst 1…4000 znaków po przycięciu; jedna linia → `line`, wiele → `commander`):
 *  1) agent ma otwarte pytanie/zgodę → 409 pending-question; 2) Terminal.app: > 200 znaków → 400 too-long {max:200},
 *  wiele linii → 400 multiline-unsupported (bez kolejki); 3) bramki gotowe → wysyłka od razu (InputService, nadawca
 *  `remote`); 4) powód przejściowy → kolejka (`queued`), trwały → 409 cant-reach {reason}.
 *
 *  Kolejka: FIFO na agenta, ≤ 5 na agenta, ≤ 20 łącznie (429 queue-full), wpis wiązany z `sessionId` (id wiersza `p:`
 *  zmienia się po przeładowaniu wtyczki). Dyspozytor co 2 s (timer tylko, gdy coś czeka) i przy każdej zmianie stanu
 *  sesji bierze czoło każdej kolejki. `sent` znika po 60 s, wpis starszy niż 12 h → `expired`. `clientId` to
 *  identyfikator gestu: ponowienie z tym samym `clientId` (także w trakcie pierwszej wysyłki) dostaje ten sam wynik bez
 *  drugiej dostawy (10 min; pamięć ginie z restartem usługi i wyłączeniem furtki). Treść promptu tylko w pamięci — log
 *  i audyt dostają długość. */
import { randomBytes } from "node:crypto";
import type { DockAgent } from "../core/dock-server";
import type { PeerInfo } from "../core/peer-guard";
import type { InputResult, InputStatus } from "../input-service";
import { RemoteCallError } from "./gate";
import { isTransient, PROMPT_MAX, TERMINAL_APP_PROMPT_MAX, type QueueState, type SlimQueueItem } from "./slim";

export const QUEUE_PER_AGENT = 5;
export const QUEUE_TOTAL = 20;
export const QUEUE_TICK_MS = 2_000;
export const QUEUE_EXPIRE_MS = 12 * 3_600_000;
export const SENT_KEEP_MS = 60_000;
/** Wpisy końcowe inne niż `sent` (failed, expired, canceled) — strona ma czas pokazać wynik. */
export const DONE_KEEP_MS = 10 * 60_000;
export const CLIENT_ID_TTL_MS = 10 * 60_000;
export const PREVIEW_MAX = 80;
const CLIENT_ID_RE = /^[A-Za-z0-9-]{8,64}$/;

/** Część rdzenia, której kolejka potrzebuje (podzbiór `RemoteCoreApi`). */
export interface QueueCore {
  agents(): { agents: DockAgent[] };
  inputStatus(id: string): InputStatus | null;
  send(req: { id: string; text: string; mode: "line" | "commander" }, peer: PeerInfo): Promise<InputResult>;
  onSessionChange?(cb: () => void): () => void;
}

interface Entry {
  id: string; deviceId: string; agentId: string; sid: string | null; text: string; mode: "line" | "commander";
  createdAt: number; state: QueueState; reason: string | null; doneAt: number | null; clientId: string; peer: PeerInfo;
  /** Podgląd i długość z chwili przyjęcia — treść (`text`) jest kasowana, gdy wpis się kończy. */
  pv: string; chars: number;
}

export type PromptResult = { result: "sent"; requestId: string; queueId: string } | { result: "queued"; queueId: string; position: number; waitingFor: string };

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface RemoteQueueOptions {
  core: () => QueueCore | null;
  now?: () => number;
  tickMs?: number;
  log?: LogFn;
  /** Audyt bez treści: {ev:"prompt", device, row, sid, outcome, reason, len}. */
  audit?: (rec: { ts: number; ev: string; device: string; row: string | null; sid: string | null; outcome: string; reason: string | null; len: number }) => void;
  /** Zmiana stanu kolejki (długie odpytywanie liczy widok od nowa). */
  onChange?: () => void;
}

export class RemoteQueue {
  private entries: Entry[] = [];
  private readonly clientIds = new Map<string, { at: number; out: Promise<PromptResult> }>();
  private timer: ReturnType<typeof setInterval> | null = null;
  private dispatching = false;
  private again = false;
  private offSession: (() => void) | null = null;
  private subscribedTo: QueueCore | null = null;
  private readonly now: () => number;
  private readonly log: LogFn;
  /** Liczba przebiegów dyspozytora (testy: brak pracy bez wpisów). */
  ticks = 0;

  constructor(private readonly opts: RemoteQueueOptions) {
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? (() => undefined);
  }

  /** Wpisy do widoku (bez treści; `preview` ≤ 80 znaków). */
  items(): (Omit<SlimQueueItem, "mine"> & { deviceId: string })[] {
    this.prune();
    return this.entries.map((e) => ({ id: e.id, agentId: e.agentId, preview: e.pv, chars: e.chars, createdAt: e.createdAt,
      state: e.state, reason: e.reason, deviceId: e.deviceId }));
  }

  get size(): number { return this.entries.filter(live).length; }

  /** `prompt` z koperty. Rzuca RemoteCallError z kodami §8.2. */
  async submit(p: { deviceId: string; id: string; text: unknown; clientId: unknown; peer: PeerInfo }): Promise<PromptResult> {
    if (typeof p.clientId !== "string" || !CLIENT_ID_RE.test(p.clientId)) throw new RemoteCallError(400, "bad-request");
    if (typeof p.text !== "string") throw new RemoteCallError(400, "bad-text");
    const text = p.text.trim();
    const len = [...text].length;
    if (!len) throw new RemoteCallError(400, "bad-text");
    if (len > PROMPT_MAX) throw new RemoteCallError(400, "too-long", { max: PROMPT_MAX });
    const now = this.now();
    this.prune();
    const key = `${p.deviceId}\n${p.clientId}`;
    const seen = this.clientIds.get(key);
    if (seen && now - seen.at < CLIENT_ID_TTL_MS) return seen.out;
    // Wynik jest zapamiętany, zanim zacznie się wysyłka: ponowienie tego samego gestu, które przyjdzie w trakcie,
    // czeka na ten sam wynik zamiast wysyłać drugi raz. Odmowa sprzed próby wysyłki nie jest pamiętana.
    const attempt = { tried: false };
    const out = this.place(p, text, len, now, attempt);
    const memo = { at: now, out };
    this.clientIds.set(key, memo);
    out.catch(() => { if (!attempt.tried && this.clientIds.get(key) === memo) this.clientIds.delete(key); });
    return out;
  }

  private async place(p: { deviceId: string; id: string; clientId: unknown; peer: PeerInfo }, text: string, len: number, now: number,
    attempt: { tried: boolean }): Promise<PromptResult> {
    const core = this.opts.core();
    if (!core) throw new RemoteCallError(503, "unavailable");
    const row = core.agents().agents.find((a) => a.id === p.id && !a.closed);
    if (!row) throw new RemoteCallError(404, "unknown");
    if (row.request?.type === "question" || row.request?.type === "permission") throw new RemoteCallError(409, "pending-question");
    const status = safe(() => core.inputStatus(p.id));
    if (!status) throw new RemoteCallError(404, "unknown");
    const multiline = text.includes("\n");
    if (status.target === "terminal-app") {
      if (multiline) throw new RemoteCallError(400, "multiline-unsupported", { max: TERMINAL_APP_PROMPT_MAX });
      if (len > TERMINAL_APP_PROMPT_MAX) throw new RemoteCallError(400, "too-long", { max: TERMINAL_APP_PROMPT_MAX });
    }
    const sid = row.sessionId ?? status.sid ?? (p.id.startsWith("c:") ? p.id.slice(2) : null);
    const entry: Entry = { id: `q_${randomBytes(6).toString("hex")}`, deviceId: p.deviceId, agentId: p.id, sid, text,
      mode: multiline ? "commander" : "line", createdAt: now, state: "queued", reason: null, doneAt: null, clientId: p.clientId as string, peer: p.peer,
      pv: preview(text), chars: len };
    const ahead = this.entries.filter((e) => live(e) && this.sameAgent(e, entry));
    if (!status.ready && !isTransient(status.reason)) {
      this.audit(entry, "refused", status.reason ?? "error");
      throw new RemoteCallError(409, "cant-reach", { reason: status.reason ?? "error" });
    }
    let out: PromptResult;
    if (status.ready && ahead.length === 0) {
      attempt.tried = true;
      const r = await this.sendNow(core, entry);
      if (r.outcome === "sent") {
        finishEntry(entry, "sent", null, this.now());
        this.entries.push(entry);
        out = { result: "sent", requestId: r.requestId, queueId: entry.id };
      } else if (r.outcome === "refused" && isTransient(r.reason)) {
        out = this.enqueue(entry, ahead.length, r.reason!);
      } else {
        const reason = r.outcome === "typed-not-submitted" ? "not-submitted" : r.reason ?? "error";
        throw new RemoteCallError(409, "cant-reach", { reason });
      }
    } else {
      out = this.enqueue(entry, ahead.length, ahead.length ? "queue" : status.reason ?? "not-ready");
    }
    this.changed();
    return out;
  }

  cancel(queueId: unknown): { canceled: true } {
    if (typeof queueId !== "string") throw new RemoteCallError(400, "bad-request");
    const e = this.entries.find((x) => x.id === queueId);
    if (!e || e.state === "canceled" || e.state === "expired") throw new RemoteCallError(404, "unknown");
    if (e.state === "sending" || e.state === "sent") throw new RemoteCallError(409, "already-sent");
    if (e.state === "failed") throw new RemoteCallError(404, "unknown");
    finishEntry(e, "canceled", null, this.now());
    this.audit(e, "canceled", null);
    this.changed();
    this.reschedule();
    return { canceled: true };
  }

  /** Odwołanie urządzenia: jego wpisy znikają (także wysyłane później). */
  dropDevice(deviceId: string): void {
    const before = this.entries.length;
    this.entries = this.entries.filter((e) => e.deviceId !== deviceId);
    for (const k of [...this.clientIds.keys()]) if (k.startsWith(`${deviceId}\n`)) this.clientIds.delete(k);
    if (this.entries.length !== before) this.changed();
    this.reschedule();
  }

  /** Wyłączenie furtki / stop usługi: wszystko znika. */
  clear(): void {
    const had = this.entries.length > 0;
    this.entries = [];
    this.clientIds.clear();
    this.reschedule();
    if (had) this.changed();
  }

  close(): void {
    this.clear();
    this.offSession?.();
    this.offSession = null;
    this.subscribedTo = null;
  }

  /** Jeden przebieg dyspozytora (timer, zmiana sesji, testy). */
  async dispatch(): Promise<void> {
    if (this.dispatching) { this.again = true; return; }
    this.dispatching = true;
    try {
      do {
        this.again = false;
        await this.dispatchOnce();
      } while (this.again);
    } finally {
      this.dispatching = false;
      this.reschedule();
    }
  }

  // ── wnętrze ──

  private enqueue(entry: Entry, ahead: number, waitingFor: string): PromptResult {
    const mine = this.entries.filter((e) => live(e) && this.sameAgent(e, entry)).length;
    if (mine >= QUEUE_PER_AGENT || this.size >= QUEUE_TOTAL) {
      this.audit(entry, "refused", "queue-full");
      throw new RemoteCallError(429, "queue-full", { max: mine >= QUEUE_PER_AGENT ? QUEUE_PER_AGENT : QUEUE_TOTAL });
    }
    entry.reason = waitingFor;
    this.entries.push(entry);
    this.audit(entry, "queued", waitingFor);
    this.reschedule();
    return { result: "queued", queueId: entry.id, position: ahead + 1, waitingFor };
  }

  private async sendNow(core: QueueCore, e: Entry): Promise<InputResult> {
    let r: InputResult;
    try { r = await core.send({ id: e.agentId, text: e.text, mode: e.mode }, e.peer); }
    catch { r = { outcome: "refused", reason: "error", requestId: "" } as InputResult; }
    this.audit(e, r.outcome, r.reason ?? null);
    return r;
  }

  /** Ponowienie gestu, którego wpis wyszedł już z kolejki, dostaje wynik dostawy zamiast dawnego „queued”. */
  private remember(e: Entry, out: PromptResult): void {
    const key = `${e.deviceId}\n${e.clientId}`;
    const memo = this.clientIds.get(key);
    if (memo) this.clientIds.set(key, { at: memo.at, out: Promise.resolve(out) });
  }

  private sameAgent(a: Entry, b: Entry): boolean {
    return a.sid && b.sid ? a.sid === b.sid : a.agentId === b.agentId;
  }

  private async dispatchOnce(): Promise<void> {
    this.ticks++;
    const now = this.now();
    let changed = false;
    for (const e of this.entries) {
      if (e.state === "queued" && now - e.createdAt >= QUEUE_EXPIRE_MS) { finishEntry(e, "expired", "expired", now); changed = true; }
    }
    const core = this.opts.core();
    if (core) {
      const heads = new Map<string, Entry>();
      for (const e of this.entries) {
        if (e.state !== "queued" && e.state !== "sending") continue;
        const k = e.sid ?? e.agentId;
        if (!heads.has(k)) heads.set(k, e);
      }
      const rows = safe(() => core.agents().agents) ?? [];
      for (const e of heads.values()) {
        if (e.state !== "queued") continue;
        const row = rows.find((a) => !a.closed && (e.sid ? a.sessionId === e.sid || a.id === `c:${e.sid}` : a.id === e.agentId))
          ?? (e.sid ? undefined : rows.find((a) => a.id === e.agentId && !a.closed));
        if (!row) { finishEntry(e, "failed", "gone", now); changed = true; this.audit(e, "failed", "gone"); continue; }
        e.agentId = row.id;
        if (row.request?.type === "question" || row.request?.type === "permission") {
          if (e.reason !== "pending") { e.reason = "pending"; changed = true; }
          continue;
        }
        const st = safe(() => core.inputStatus(row.id));
        if (!st) { finishEntry(e, "failed", "gone", now); changed = true; this.audit(e, "failed", "gone"); continue; }
        if (!st.ready) {
          const reason = st.reason ?? "not-ready";
          if (!isTransient(reason)) { finishEntry(e, "failed", reason, now); this.audit(e, "failed", reason); }
          else if (e.reason !== reason) e.reason = reason;
          else continue;
          changed = true;
          continue;
        }
        e.state = "sending";
        this.changed();
        const r = await this.sendNow(core, e);
        if ((e.state as QueueState) !== "sending") continue; // skasowany w trakcie (odwołanie, wyłączenie)
        if (r.outcome === "sent") { finishEntry(e, "sent", null, this.now()); this.remember(e, { result: "sent", requestId: r.requestId, queueId: e.id }); }
        else if (r.outcome === "typed-not-submitted") finishEntry(e, "failed", "not-submitted", this.now());
        else if (isTransient(r.reason)) { e.state = "queued"; e.reason = r.reason ?? "not-ready"; }
        else finishEntry(e, "failed", r.reason ?? "error", this.now());
        changed = true;
      }
    }
    if (this.prune()) changed = true;
    if (changed) this.changed();
  }

  /** Usuwa wpisy końcowe po czasie i stare `clientId`; true = coś zniknęło. */
  private prune(): boolean {
    const now = this.now();
    const before = this.entries.length;
    this.entries = this.entries.filter((e) => e.doneAt === null || now - e.doneAt < (e.state === "sent" || e.state === "canceled" ? SENT_KEEP_MS : DONE_KEEP_MS));
    for (const [k, v] of this.clientIds) if (now - v.at >= CLIENT_ID_TTL_MS) this.clientIds.delete(k);
    return this.entries.length !== before;
  }

  /** Timer dyspozytora tylko wtedy, gdy coś czeka; subskrypcja zmian sesji rdzenia. */
  private reschedule(): void {
    const pending = this.entries.some((e) => e.state === "queued");
    const core = pending ? this.opts.core() : null;
    if (core && core !== this.subscribedTo) {
      this.offSession?.();
      this.offSession = core.onSessionChange?.(() => { void this.dispatch(); }) ?? null;
      this.subscribedTo = core;
    }
    if (pending && !this.timer) {
      this.timer = setInterval(() => { void this.dispatch(); }, this.opts.tickMs ?? QUEUE_TICK_MS);
      this.timer.unref?.();
    } else if (!pending && this.timer) {
      clearInterval(this.timer);
      this.timer = null;
      this.offSession?.();
      this.offSession = null;
      this.subscribedTo = null;
    }
  }

  private changed(): void {
    try { this.opts.onChange?.(); } catch { /* widok jest dodatkiem */ }
  }

  private audit(e: Entry, outcome: string, reason: string | null): void {
    this.log("remote.prompt", { outcome, reason });
    try {
      this.opts.audit?.({ ts: this.now(), ev: "prompt", device: e.deviceId, row: e.agentId, sid: e.sid, outcome, reason, len: e.chars });
    } catch { /* audyt nie zatrzymuje kolejki */ }
  }
}

function finishEntry(e: Entry, state: QueueState, reason: string | null, at: number): void {
  e.state = state;
  e.reason = reason;
  e.doneAt = at;
  // Treść nie jest już potrzebna — nie trzymamy jej w pamięci dłużej niż trzeba.
  e.text = "";
}

const live = (e: Entry) => e.state === "queued" || e.state === "sending";

function preview(text: string): string {
  // eslint-disable-next-line no-control-regex
  const t = text.replace(/[\u0000-\u001f\u007f-\u009f]+/g, " ").replace(/\s+/g, " ").trim();
  return [...t].length > PREVIEW_MAX ? [...t].slice(0, PREVIEW_MAX - 1).join("") + "…" : t;
}

function safe<T>(f: () => T): T | null {
  try { return f(); } catch { return null; }
}
