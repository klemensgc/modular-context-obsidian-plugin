/** Multiplayer: inbox (recipient), outbox (sender) and settings on disk. Every state change goes through
 *  `updateInbound`/`updateOutbound`, which check the expected source state and the transition table, so a
 *  terminal task can never move again. Writes are atomic (0600, directory 0700), one queue per file.
 *
 *  `createInboundDurable`, `commitInbound`, `createOutboundDurable`, `commitOutbound` and `commitConfig` write first and change memory
 *  only once the file is on disk: what the other side can read, and what the person was told is saved, is what a
 *  restart reads back. A failed write throws PersistError and leaves memory as it was.
 *
 *  Durable changes of one file are serialized with the change applied to memory: memory takes a change inside the
 *  write queue, right after its file is on disk and before the next snapshot of that file is taken, so a second
 *  durable change of another record never writes a file without the first one.
 *
 *  One durable change of a record at a time: while `commitInbound`/`commitOutbound` writes a record, another commit of
 *  the same record is refused at once (StoreError `in-progress`, nothing written), so two quick gestures never leave on
 *  disk a text the person was told was not saved. A record changed in memory during the write (a lowering such as an
 *  expiry or a cancel) is refused with `state-changed` only after the file holds memory again. */
import { join } from "node:path";
import { FILES } from "./constants";
import { AtomicJsonFile, PersistError, persistCause, readJsonFile } from "./fsx";
import { isObj, sanitizeConfig } from "./schema";
import {
  AGENT_STAGES, DEFAULT_CONFIG, INBOUND_TRANSITIONS, LAST_TRY_WHYS, type AgentStage, OUTBOUND_TRANSITIONS, type InboundState, type InboundTask, type LastTryWhy, type MpConfig,
  type OutboundState, type OutboundTask,
} from "./types";

export class StoreError extends Error {
  /** `refused`: a caller's guard, checked in the write queue, refused the change (`detail` says why). */
  constructor(readonly code: "not-found" | "state-changed" | "bad-transition" | "duplicate" | "in-progress" | "too-many-open" | "refused",
    readonly detail: string | null = null) { super(code); }
}

type ConfigPatch = Partial<Pick<MpConfig, "acceptRequests" | "reviewAnswers" | "ownControl" | "ownControlSeal" | "agentProjects" | "agentProjectsSeal" | "agentV">>;

/** Only the state "on" carries a seal; turning the switch off drops it. */
function mergeConfig(cfg: MpConfig, patch: ConfigPatch): MpConfig {
  const next: MpConfig = { ...cfg, ...patch, v: 1 };
  if (next.ownControl !== true) next.ownControlSeal = null;
  // An empty list carries neither the list nor its seal.
  if (!next.agentProjects?.length) { delete next.agentProjects; delete next.agentProjectsSeal; }
  return next;
}

const INBOUND_STATES = new Set(Object.keys(INBOUND_TRANSITIONS));
const OUTBOUND_STATES = new Set(Object.keys(OUTBOUND_TRANSITIONS));

export class MultiplayerStore {
  private inbox: InboundTask[] = [];
  private outbox: OutboundTask[] = [];
  private cfg: MpConfig = { ...DEFAULT_CONFIG };
  private readonly inboxFile: AtomicJsonFile;
  private readonly outboxFile: AtomicJsonFile;
  private readonly configFile: AtomicJsonFile;
  /** Records with a durable commit under way (`in:<id>`, `out:<id>`). */
  private readonly committing = new Set<string>();
  /** Snapshots of each file: how many were taken, which one is being written, and the last one on disk. A change made
   *  in memory when `mark()` was N is on disk once `savedMark()` > N (any later write of the file carries it). */
  private readonly marks = { inbox: { taken: 0, writing: 0, saved: 0 }, outbox: { taken: 0, writing: 0, saved: 0 } };
  /** Called after every change of an inbound task (live view streams follow the task). Errors are swallowed. */
  onInboundChange: ((t: InboundTask) => void) | null = null;

  constructor(readonly dir: string, private readonly now: () => number = Date.now, onError: (e: unknown) => void = () => undefined) {
    this.inboxFile = new AtomicJsonFile(join(dir, FILES.inbox), onError);
    this.outboxFile = new AtomicJsonFile(join(dir, FILES.outbox), onError);
    this.configFile = new AtomicJsonFile(join(dir, FILES.config), onError);
  }

  /** `controlValid` (with `keyPolicy: "supervisor-only"`): `ownControl:true` without a valid seal is read as off. */
  /** `reviewOff` (the beta): answer review has no screen yet, so `reviewAnswers:true` in the file is read as off. */
  async load(controlValid?: (c: MpConfig) => boolean, opts: { reviewOff?: boolean } = {}): Promise<void> {
    const inbox = await readJsonFile(this.inboxFile.path, this.now);
    const outbox = await readJsonFile(this.outboxFile.path, this.now);
    const cfg = await readJsonFile(this.configFile.path, this.now);
    this.inbox = isObj(inbox) && inbox.v === 1 && Array.isArray(inbox.tasks)
      ? inbox.tasks.filter((t): t is InboundTask => isObj(t) && typeof t.id === "string" && INBOUND_STATES.has(t.state as string)).map(cleanInbound) : [];
    this.outbox = isObj(outbox) && outbox.v === 1 && Array.isArray(outbox.tasks)
      ? outbox.tasks.filter((t): t is OutboundTask => isObj(t) && typeof t.id === "string" && OUTBOUND_STATES.has(t.state as string)).map(cleanOutbound) : [];
    this.cfg = sanitizeConfig(cfg);
    if (controlValid && this.cfg.ownControl && !controlValid(this.cfg)) this.cfg = { ...this.cfg, ownControl: false, ownControlSeal: null };
    if (opts.reviewOff) this.cfg = { ...this.cfg, reviewAnswers: false };
  }

  flush(): Promise<unknown> { return Promise.all([this.inboxFile.flush(), this.outboxFile.flush(), this.configFile.flush()]); }

  // ── settings ──
  config(): MpConfig { return { ...this.cfg }; }
  /** Applies the change in memory at once (the write follows in the background). The service uses it only for
   *  lowering (switches off); turning a switch on goes through `commitConfig`. */
  setConfig(patch: ConfigPatch): MpConfig {
    this.cfg = mergeConfig(this.cfg, patch);
    void this.configFile.write(() => this.cfg);
    return this.config();
  }

  /** Raising (a switch on): written first, memory takes the change only once the file is on disk. A failed write
   *  throws PersistError and leaves memory as it was. One raise at a time (StoreError `in-progress`); settings changed
   *  in memory during the write (a lowering) are kept and the raise is refused with `state-changed` once the file
   *  holds memory again. */
  async commitConfig(patch: ConfigPatch): Promise<MpConfig> {
    if (this.committing.has("cfg")) throw new StoreError("in-progress");
    this.committing.add("cfg");
    try {
      let base: MpConfig | null = null;
      let applied = false;
      await this.configFile.commit(() => {
        base = this.cfg;
        return mergeConfig(this.cfg, patch);
      }, () => {
        if (this.cfg !== base) return;
        this.cfg = mergeConfig(this.cfg, patch);
        applied = true;
      }).catch(notSaved);
      if (!applied) {
        await this.persistConfig().catch(() => undefined);
        throw new StoreError("state-changed");
      }
      return this.config();
    } finally { this.committing.delete("cfg"); }
  }

  /** Writes the settings now; resolves once they are on disk, PersistError otherwise (memory keeps the change). */
  persistConfig(): Promise<void> {
    return this.configFile.commit(() => this.cfg).catch((e) => { throw new PersistError(persistCause(e)); });
  }

  mark(file: "inbox" | "outbox"): number { return this.marks[file].taken; }
  savedMark(file: "inbox" | "outbox"): number { return this.marks[file].saved; }
  private took(file: "inbox" | "outbox"): void { const m = this.marks[file]; m.writing = ++m.taken; }
  private landed(file: "inbox" | "outbox"): void { const m = this.marks[file]; m.saved = Math.max(m.saved, m.writing); }

  // ── inbox ──
  listInbound(): InboundTask[] { return this.inbox.map(clone); }
  /** Requests of a pair still waiting for the person here (received or answering). */
  openInboundCount(peerId: string): number {
    // Etap 2: a request the agent that answers still has (queued or reading, no proposal yet) counts as open too, so one
    // pair cannot pile up runs past OPEN_PER_PAIR_MAX (the next request is held at the sender and tried again later).
    return this.inbox.filter((t) => t.peerId === peerId && (t.state === "received" || t.state === "answering"
      || (t.state === "allowed" && t.executor?.kind === "superagent" && !t.proposal))).length;
  }
  persistInbox(): Promise<void> {
    return this.inboxFile.commit(() => { this.took("inbox"); return { v: 1, tasks: this.inbox }; }, () => this.landed("inbox"))
      .catch((e) => { throw new PersistError(persistCause(e)); });
  }
  /** `openMax`: refused with StoreError `too-many-open` when the pair already has that many open requests. `guard`: a
   *  reason to refuse (StoreError `refused` with that detail), for example the pair was removed or paused meanwhile.
   *  All conditions are checked when the queued step runs, so changes made while the request waited count. `guard` is
   *  asked again once the file is on disk: a change made during the write itself (the pair removed meanwhile) still
   *  refuses the request, which then never enters memory and is dropped from the file again. */
  async createInboundDurable(t: InboundTask, opts: { openMax?: number | null; guard?: () => string | null } = {}): Promise<InboundTask> {
    if (this.inbox.some((x) => x.id === t.id)) throw new StoreError("duplicate");
    const rec = clone(t);
    const openMax = opts.openMax ?? null;
    let late = null as string | null;
    await this.inboxFile.commit(() => {
      if (this.inbox.some((x) => x.id === rec.id)) throw new StoreError("duplicate");
      const why = opts.guard?.() ?? null;
      if (why) throw new StoreError("refused", why);
      if (openMax !== null && this.openInboundCount(rec.peerId) >= openMax) throw new StoreError("too-many-open");
      this.took("inbox");
      return { v: 1, tasks: [...this.inbox, rec] };
    }, () => {
      this.landed("inbox");
      late = opts.guard?.() ?? null;
      if (!late) this.inbox.push(rec);
    }).catch(notSaved);
    if (late) {
      // A failed rewrite leaves the record on disk only; a restart closes requests of a pair that is gone.
      await this.persistInbox().catch(() => undefined);
      throw new StoreError("refused", late);
    }
    return clone(rec);
  }
  async commitInbound(id: string, patch: Partial<InboundTask>, opts: { expectState?: InboundState | readonly InboundState[] } = {}): Promise<InboundTask> {
    const t = this.inbox.find((x) => x.id === id);
    if (!t) throw new StoreError("not-found");
    checkTransition(t.state, patch.state, opts.expectState, INBOUND_TRANSITIONS);
    const lock = `in:${id}`;
    if (this.committing.has(lock)) throw new StoreError("in-progress");
    this.committing.add(lock);
    try {
      const from = t.state;
      const moved = () => !this.inbox.includes(t) || t.state !== from;
      let next: InboundTask | null = null;
      let applied = false;
      // Built when the queued step runs, so a change of other fields made meanwhile is kept.
      await this.inboxFile.commit(() => {
        if (moved()) throw new StoreError("state-changed");
        const n: InboundTask = { ...clone(t), ...clone(patch), updatedAt: this.now() };
        next = n;
        this.took("inbox");
        return { v: 1, tasks: this.inbox.map((x) => (x === t ? n : x)) };
      }, () => {
        this.landed("inbox");
        if (moved() || !next) return;
        Object.assign(t, next);
        applied = true;
      }).catch(notSaved);
      if (!applied) {
        await this.persistInbox().catch(() => undefined);
        throw new StoreError("state-changed");
      }
      if (this.onInboundChange) { try { this.onInboundChange(clone(t)); } catch { /* listener */ } }
      return clone(t);
    } finally { this.committing.delete(lock); }
  }
  getInbound(id: string): InboundTask | null { const t = this.inbox.find((x) => x.id === id); return t ? clone(t) : null; }
  /** Idempotency per pair (tasks belong to the pair, not to the login: two Macs of one person never share tasks). */
  findInboundByMessage(peerId: string, messageId: string): InboundTask | null {
    const t = this.inbox.find((x) => x.peerId === peerId && x.messageId === messageId);
    return t ? clone(t) : null;
  }
  createInbound(t: InboundTask): InboundTask {
    if (this.inbox.some((x) => x.id === t.id)) throw new StoreError("duplicate");
    this.inbox.push(clone(t));
    this.saveInbox();
    return clone(t);
  }
  /** Atomic transition with a source-state check; patch without `state` only updates fields. */
  updateInbound(id: string, patch: Partial<InboundTask>, opts: { expectState?: InboundState | readonly InboundState[] } = {}): InboundTask {
    const t = this.inbox.find((x) => x.id === id);
    if (!t) throw new StoreError("not-found");
    checkTransition(t.state, patch.state, opts.expectState, INBOUND_TRANSITIONS);
    Object.assign(t, patch, { updatedAt: this.now() });
    this.saveInbox();
    if (this.onInboundChange) { try { this.onInboundChange(clone(t)); } catch { /* listener */ } }
    return clone(t);
  }
  /** A field change kept in memory only (no state change, no write of its own): the next write of the inbox carries
   *  it. For counters that change often and matter little after a restart. */
  noteInbound(id: string, patch: Partial<Omit<InboundTask, "state">>, opts: { expectState?: InboundState | readonly InboundState[] } = {}): InboundTask {
    const t = this.inbox.find((x) => x.id === id);
    if (!t) throw new StoreError("not-found");
    checkTransition(t.state, undefined, opts.expectState, INBOUND_TRANSITIONS);
    Object.assign(t, patch);
    return clone(t);
  }

  // ── outbox ──
  listOutbound(): OutboundTask[] { return this.outbox.map(clone); }
  persistOutbox(): Promise<void> {
    return this.outboxFile.commit(() => { this.took("outbox"); return { v: 1, tasks: this.outbox }; }, () => this.landed("outbox"))
      .catch((e) => { throw new PersistError(persistCause(e)); });
  }
  async createOutboundDurable(t: OutboundTask): Promise<OutboundTask> {
    if (this.outbox.some((x) => x.id === t.id)) throw new StoreError("duplicate");
    const rec = clone(t);
    await this.outboxFile.commit(() => {
      if (this.outbox.some((x) => x.id === rec.id)) throw new StoreError("duplicate");
      this.took("outbox");
      return { v: 1, tasks: [...this.outbox, rec] };
    }, () => { this.landed("outbox"); this.outbox.push(rec); }).catch(notSaved);
    return clone(rec);
  }
  async commitOutbound(id: string, patch: Partial<OutboundTask>, opts: { expectState?: OutboundState | readonly OutboundState[] } = {}): Promise<OutboundTask> {
    const t = this.outbox.find((x) => x.id === id);
    if (!t) throw new StoreError("not-found");
    checkTransition(t.state, patch.state, opts.expectState, OUTBOUND_TRANSITIONS);
    const lock = `out:${id}`;
    if (this.committing.has(lock)) throw new StoreError("in-progress");
    this.committing.add(lock);
    try {
      const from = t.state;
      const moved = () => !this.outbox.includes(t) || t.state !== from;
      let next: OutboundTask | null = null;
      let applied = false;
      await this.outboxFile.commit(() => {
        if (moved()) throw new StoreError("state-changed");
        const n: OutboundTask = { ...clone(t), ...clone(patch) };
        next = n;
        this.took("outbox");
        return { v: 1, tasks: this.outbox.map((x) => (x === t ? n : x)) };
      }, () => {
        this.landed("outbox");
        if (moved() || !next) return;
        Object.assign(t, next);
        applied = true;
      }).catch(notSaved);
      if (!applied) {
        await this.persistOutbox().catch(() => undefined);
        throw new StoreError("state-changed");
      }
      return clone(t);
    } finally { this.committing.delete(lock); }
  }
  getOutbound(id: string): OutboundTask | null { const t = this.outbox.find((x) => x.id === id); return t ? clone(t) : null; }
  createOutbound(t: OutboundTask): OutboundTask {
    if (this.outbox.some((x) => x.id === t.id)) throw new StoreError("duplicate");
    this.outbox.push(clone(t));
    this.saveOutbox();
    return clone(t);
  }
  updateOutbound(id: string, patch: Partial<OutboundTask>, opts: { expectState?: OutboundState | readonly OutboundState[] } = {}): OutboundTask {
    const t = this.outbox.find((x) => x.id === id);
    if (!t) throw new StoreError("not-found");
    checkTransition(t.state, patch.state, opts.expectState, OUTBOUND_TRANSITIONS);
    Object.assign(t, patch);
    this.saveOutbox();
    return clone(t);
  }

  private saveInbox(): void { this.persistInbox().catch(() => undefined); }
  private saveOutbox(): void { this.persistOutbox().catch(() => undefined); }
}

function checkTransition<S extends string>(from: S, to: S | undefined, expect: S | readonly S[] | undefined, table: Readonly<Record<S, readonly S[]>>): void {
  if (expect !== undefined) {
    const list = (Array.isArray(expect) ? expect : [expect]) as readonly S[];
    if (!list.includes(from)) throw new StoreError("state-changed");
  }
  if (to === undefined || to === from) {
    if (table[from].length === 0 && to === from) throw new StoreError("bad-transition");
    return;
  }
  if (!table[from].includes(to)) throw new StoreError("bad-transition");
}

/** A queued durable step refused by its own precondition keeps its StoreError; anything else is a failed write. */
function notSaved(e: unknown): never {
  if (e instanceof StoreError) throw e;
  throw new PersistError(persistCause(e));
}

const clone = <T>(v: T): T => JSON.parse(JSON.stringify(v)) as T;

const CODE_RE = /^[a-z][a-z0-9-]{0,39}$/;
const isStamp = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;

/** Optional fields of etap 1 read from disk: kept only in their own shape, anything else is dropped (an older build
 *  never wrote them; a damaged file never puts garbage on a screen). */
function cleanOutbound(t: OutboundTask): OutboundTask {
  const lt = t.lastTry as unknown;
  if (lt !== undefined) {
    const ok = isObj(lt) && isStamp(lt.at) && (LAST_TRY_WHYS as readonly unknown[]).includes(lt.why);
    t.lastTry = ok ? { at: (lt as { at: number }).at, why: (lt as { why: LastTryWhy }).why } : null;
  }
  if (t.remoteWait !== undefined && !(typeof t.remoteWait === "string" && CODE_RE.test(t.remoteWait))) t.remoteWait = null;
  if (t.remoteDecideBy !== undefined && !isStamp(t.remoteDecideBy)) t.remoteDecideBy = null;
  if (t.note !== undefined && t.note !== "update") delete t.note;
  if (t.hidden !== undefined && !(isStamp(t.hidden) && t.hidden > 0 && t.hidden < 1000)) delete t.hidden;
  const ra = t.remoteAgent as unknown;
  if (ra !== undefined) t.remoteAgent = isObj(ra) && (AGENT_STAGES as readonly unknown[]).includes(ra.stage) && isStamp(ra.since)
    ? { stage: ra.stage as AgentStage, since: ra.since as number } : null;
  if (t.executorKind !== undefined && t.executorKind !== null && !["codex-task", "claude-session", "superagent"].includes(t.executorKind)) t.executorKind = null;
  return t;
}

function cleanInbound(t: InboundTask): InboundTask {
  const w = t.execWait as unknown;
  if (w !== undefined) {
    const ok = isObj(w) && typeof w.reason === "string" && CODE_RE.test(w.reason) && isStamp(w.since) && isStamp(w.tries);
    t.execWait = ok ? { reason: (w as { reason: string }).reason, since: (w as { since: number }).since, tries: (w as { tries: number }).tries } : null;
  }
  if (t.note !== undefined && t.note !== "update") delete t.note;
  // Etap 2 (executor `superagent`): each field only in its own shape; a damaged one is dropped.
  const ex = t.executor as unknown;
  if (isObj(ex) && ex.kind === "superagent") {
    const ok = typeof ex.auto === "boolean" && Array.isArray(ex.projects) && ex.projects.every((p) => typeof p === "string" && p.startsWith("/"));
    t.executor = ok ? { kind: "superagent", auto: ex.auto as boolean, projects: (ex.projects as string[]).slice(0, 50) } : null;
  }
  const st = t.agentStage as unknown;
  if (st !== undefined) t.agentStage = isObj(st) && (AGENT_STAGES as readonly unknown[]).includes(st.stage) && isStamp(st.since)
    ? { stage: st.stage as AgentStage, since: st.since as number } : null;
  const ag = t.agent as unknown;
  if (ag !== undefined) t.agent = isObj(ag) && isStamp(ag.pid) && typeof ag.started === "string" && typeof ag.bin === "string" && isStamp(ag.tries)
    ? { pid: ag.pid as number, started: ag.started as string, bin: ag.bin as string, tries: ag.tries as number, ...(typeof ag.ended === "boolean" ? { ended: ag.ended } : {}) } : null;
  const pr = t.proposal as unknown;
  if (pr !== undefined) t.proposal = isObj(pr) && typeof pr.summary === "string" && isStamp(pr.at) && (pr.project === null || typeof pr.project === "string")
    ? { summary: (pr.summary as string).slice(0, 400), project: pr.project as string | null, at: pr.at as number } : null;
  const oa = t.ownerAsk as unknown;
  if (oa !== undefined) t.ownerAsk = isObj(oa) && typeof oa.text === "string" && isStamp(oa.askedAt)
    ? { text: (oa.text as string).slice(0, 400), askedAt: oa.askedAt as number,
      ...(typeof oa.reply === "string" && isStamp(oa.repliedAt) ? { reply: (oa.reply as string).slice(0, 4000), repliedAt: oa.repliedAt as number } : {}) } : null;
  return t;
}
