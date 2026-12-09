/** Multiplayer (experimental, off by default): assembly of the core package.
 *
 *  Lives only in daemon mode with a supervisor on stdin; switched on and off only by the `multiplayer.state` frame.
 *  Disabled = the entrance socket is closed, the sender queue is stopped and every `/api/multiplayer/*` route answers
 *  404; state on disk stays. The clock is injected (tests run 10 min and 24 h on a fake clock).
 *
 *  Installation key (`keyPolicy`): `"supervisor-only"` = the key comes only from the app (frame `multiplayer.key`, in
 *  memory, never on disk); without it the feature stays off. `"file-ok"` = `identity.json` in the directory, only for
 *  cores built directly in tests. The real service always uses `"supervisor-only"`.
 *
 *  Role `own` (`ownReady`, seals): with `"supervisor-only"` a role and the switch `ownControl` count only when the key
 *  came from the app and they carry a seal of that key (`own-seal.ts`); only the app process may raise them (local
 *  routes, 403 `app-only`). With `"file-ok"` the older sandbox behaviour stays (no seals).
 *
 *  Seals of pairs and content (`"supervisor-only"`): a pair counts as trusted only with a seal of the installation key
 *  over its id, key, login and address, and a question, an answer or a decline reason read from disk leaves this Mac
 *  only with the seal this service made when it wrote it (at the human's gesture, or when it saved the agent's answer). Raising trust is written first and takes effect only once it is on
 *  disk (503 `not-saved` otherwise); lowering takes effect at once.
 *
 *  Beta (`beta`, on unless a test turns it off): between people a question answered by the person and a request to the
 *  person's agent exist, one text part each; the second only once the app's frame says it shows them
 *  (`agentRequests`). Files for review, chains, answer review and the live view have no screens
 *  yet: the entrance refuses them (`not-in-beta`), the agent card does not announce them and the local routes refuse
 *  to start them. */
import { randomBytes } from "node:crypto";
import type { AgentCard } from "@a2a-js/sdk";
import { A2A_BASE_PATH, A2A_VERSION, DECIDE_MS, EXT_MP, EXT_OWN, EXT_SIG, LINK_BAD_REQUEST, LINK_ENDS_MAX, OUTBOX_TTL_MS, OWED_RETRY_FIRST_MS, RETRY_MAX_MS, RUNNER_TICK_MS } from "./constants";
import { OutboundError } from "./outbound";
import { parseMultiplayerFrame, parseMultiplayerKeyFrame, type MultiplayerStateFrame } from "./frames";
import { ensurePrivateDir } from "./fsx";
import { MpJournal } from "./journal";
import { NonceCache } from "./nonce-cache";
import { PeerClient, type ConnectTarget } from "./peer-client";
import { PeerGate, type PeerGateStatus } from "./peer-gate";
import { canonicalHash, MultiplayerRequestHandler } from "./request-handler";
import { newMessageId, OutboxRunner } from "./outbox-runner";
import { keyWords, loadFileSigner, retireIdentityFile, signerFromJwk, type RetireOutcome, type Signer } from "./signer";
import { canonicalJson, contentSealValid, ownControlSealValid, ownGrantValid, pairSealCheck, sealContent, sealOwnControl, sealOwnGrant, sealPair, type ContentSubject } from "./own-seal";
import { sha256hex } from "./signature";
import { MultiplayerStore } from "./store";
import { APP_ONLY_ACTIONS, FileTrustStore, HumanApproval, TrustError, type LinkRecord, type PeerChange, type TrustStore } from "./trust-store";
import { encodeInviteLink, parseInviteLink, sanitizeDisplayName } from "./schema";
import { verifyP256 } from "../remote/envelope";
import { LiveHub } from "./live-hub";
import { LiveWatcher } from "./live-client";
import type { PeopleAsk } from "../remote/people";
import { INBOUND_TERMINAL, OUTBOUND_TERMINAL, type AttachmentRecord, type InboundTask, type JournalEvent, type MpConfig, type OutboundTask, type PeerRecord, type RequestKind } from "./types";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

/** Where the installation key may come from (see the file header). */
export type KeyPolicy = "supervisor-only" | "file-ok";

/** Outcome of a key frame; every value except `ok` is a class for the log, never the key itself. */
export type KeyFrameOutcome = "ok" | "key-unwanted" | "key-again" | "key-late" | "bad";

export interface MultiplayerCoreOptions {
  /** `<dockDir>/multiplayer` */
  dir: string;
  /** `DockPaths.peerPort`; null = the entrance never opens (`no-port`). */
  peerPort: number | null;
  /** Local http addresses on test ports are accepted (custom MC_DOCK_DIR). It does not decide where the key comes from. */
  sandbox: boolean;
  /** Default: `"file-ok"` only when `sandbox === true`, otherwise `"supervisor-only"`. `dockd` always passes `"supervisor-only"`. */
  keyPolicy?: KeyPolicy;
  version: string;
  now?: () => number;
  log?: LogFn;
  /** Tests: where to connect for a peer address (stand-in for `tailscale serve`). */
  connect?: (address: string) => ConnectTarget;
  /** Tests: a ready signer instead of `identity.json` (with `"supervisor-only"` it does not count as a key from the app). */
  signer?: Signer;
  /** Timer period of the sender queue and expiry sweep (0 = no timers; tests call `tick()`). */
  tickMs?: number;
  /** Live view (stage 1b). false = behave as a stage-1 node: no streaming in the card, entrance answers
   *  UnsupportedOperation, no subscriptions as a sender (tests of backward compatibility). Default true. */
  liveView?: boolean;
  /** Tests: shorter live view timings. */
  liveTimings?: { hbMs?: number; connMaxMs?: number; silenceMs?: number; reconnectMs?: number };
  /** The beta scope between people (default true). false = the whole protocol, only for tests of parts that come later. */
  beta?: boolean;
  /** Requests to this person's agent in the beta, whatever the frame says (tests). The real service takes them only
   *  once the app's frame carries `agentRequests: true`. */
  agentRequests?: boolean;
}

export interface MultiplayerEvents {
  onInbound?: (t: InboundTask) => void;
  onOutboundUpdate?: (t: OutboundTask) => void;
  onPeer?: (ev: string, p: PeerRecord) => void;
  /** The supervisor frame switched the feature on (the flow package starts its parts lazily here). */
  onEnabled?: () => void;
  /** Stage 1c: an own-prompt arrived already approved (the flow starts the hand-off). */
  onOwnPrompt?: (t: InboundTask) => void;
  /** The sender canceled an inbound task (the flow drops grants and interrupts a working own-prompt). */
  onCanceled?: (before: InboundTask, after: InboundTask) => void;
  /** Lowering: requests from people stopped being accepted, or the feature was switched off (the flow stops every
   *  request of another person an agent of this Mac works on). */
  onLowered?: (why: "not-accepting" | "disabled") => Promise<unknown>;
  /** Trust may have gone down (a pair changed, or `ownControl` was turned off): the flow ends every approved request
   *  that may no longer run here (`inboundPermitted`). */
  onTrustLowered?: () => Promise<unknown>;
  /** A request that may have reached a session was closed because its pair lost trust (the flow sends Esc). */
  onClosed?: (before: InboundTask) => void;
}

export interface NewOutbound {
  peerId: string;
  kind: RequestKind;
  quote: string;
  attachment: AttachmentRecord | null;
  returnTo: string | null;
  /** Name of the `returnTo` session at the preview (display only). */
  returnName?: string | null;
  depth?: number;
  chainParent?: string | null;
  referenceTaskIds?: string[];
  /** Chain: login of the person who asked us (the owner of the parent inbound task). */
  parentLogin?: string | null;
  /** own-prompt (stage 1c): the session on the target Mac. */
  ownSid?: string | null;
}

export class MultiplayerCore {
  readonly events: MultiplayerEvents = {};
  signer!: Signer;
  trust!: FileTrustStore;
  store!: MultiplayerStore;
  nonces!: NonceCache;
  journal!: MpJournal;
  handler!: MultiplayerRequestHandler;
  gate!: PeerGate;
  client!: PeerClient;
  runner!: OutboxRunner;
  /** Live view: recipient buffer and streams (null on a stage-1 node). */
  hub: LiveHub | null = null;
  /** Live view: sender subscriptions (null on a stage-1 node). */
  watcher: LiveWatcher | null = null;
  /** Stage 1c: agents of this Mac for another Mac of ours with the role `own` (set by the flow; rows without content). */
  ownAgents: (() => unknown[]) | null = null;
  private frame: MultiplayerStateFrame | null = null;
  private sweep: ReturnType<typeof setInterval> | null = null;
  private readonly now: () => number;
  private readonly log: LogFn;
  private ready: Promise<void> | null = null;
  /** Inbound tasks lowered in this process but not yet on disk (a stop), as they are on disk, with the inbox mark of
   *  the change: the other side reads this copy until a write of inbox.json taken after the change lands (the retry,
   *  or any other write), so it never reads a change a restart would undo. */
  readonly heldInbound = new Map<string, { before: InboundTask; mark: number }>();
  /** Inbound answers and decline reasons read from disk without a valid seal: never handed to the other side. */
  private readonly unsealedIn = new Set<string>();
  readonly keyPolicy: KeyPolicy;
  /** Key from the app's frame (memory only). */
  private appSigner: Signer | null = null;
  private keyFrameSeen = false;
  private retired: Exclude<RetireOutcome, "none"> | null = null;
  /** Removal of an old key file, started by the key frame; `init()` waits for it (the state frame may follow at once). */
  private retiring: Promise<void> = Promise.resolve();

  constructor(private readonly o: MultiplayerCoreOptions) {
    this.now = o.now ?? Date.now;
    this.log = o.log ?? (() => undefined);
    this.keyPolicy = o.keyPolicy ?? (o.sandbox === true ? "file-ok" : "supervisor-only");
    this.beta = o.beta !== false;
  }

  /** Between people only questions answered by the person (see the file header). */
  readonly beta: boolean;

  /** Requests to an agent between people: the whole protocol has them; the beta only once the app said it shows them
   *  (frame `agentRequests`). Off: the agent card does not announce `ask-agent`, the entrance and the local routes
   *  refuse it (`not-in-beta`), so a request nobody on this Mac could see never waits here. */
  get agentRequests(): boolean { return !this.beta || this.o.agentRequests === true || this.frame?.agentRequests === true; }

  /** The installation key came from the app with the supervisor frame. */
  get keyFromApp(): boolean { return this.appSigner !== null; }

  /** A key is available for `init()`: the app's key, a test signer, or (only with `"file-ok"`) the file. */
  private get hasKey(): boolean { return this.keyPolicy === "file-ok" || this.appSigner !== null || this.o.signer !== undefined; }

  /** Supervisor frame `multiplayer.key` (raw object after JSON.parse). Accepted once, only with `"supervisor-only"`,
   *  only before the core is initialised. An old `identity.json` is removed (never imported). Logs carry the class only. */
  async acceptKey(raw: Record<string, unknown>): Promise<KeyFrameOutcome> {
    const out = await this.takeKey(raw);
    if (out !== "ok") this.log("mp.key.skipped", { why: out });
    return out;
  }

  private async takeKey(raw: Record<string, unknown>): Promise<KeyFrameOutcome> {
    if (this.keyPolicy !== "supervisor-only") return "key-unwanted";
    if (this.keyFrameSeen) return "key-again";
    this.keyFrameSeen = true;
    const f = parseMultiplayerKeyFrame(raw);
    const s = f ? signerFromJwk(f.jwk) : null;
    if (!s) return "bad";
    if (this.ready) return "key-late";
    this.appSigner = s;
    this.log("mp.key.accepted", { keyId: s.keyId() });
    this.retiring = retireIdentityFile(this.o.dir).then((r) => {
      if (r === "none") return;
      this.retired = r;
      this.log(r === "failed" ? "mp.identity.retire-failed" : "mp.identity.retired", r === "failed" ? {} : { kind: r });
    });
    await this.retiring;
    return "ok";
  }

  init(): Promise<void> {
    // Without a key nothing is built and nothing is remembered: a later key frame can still start the core.
    if (!this.ready && !this.hasKey) return Promise.reject(new Error("mp-no-key"));
    if (this.ready) return this.ready;
    const run = (async () => {
      await this.retiring;
      await ensurePrivateDir(this.o.dir);
      const onErr = () => this.log("mp.store.write-failed");
      this.signer = this.keyPolicy === "file-ok"
        ? this.o.signer ?? await loadFileSigner(this.o.dir, this.now)
        : (this.appSigner ?? this.o.signer)!;
      this.trust = new FileTrustStore(this.o.dir, this.now, onErr);
      this.store = new MultiplayerStore(this.o.dir, this.now, onErr);
      this.nonces = new NonceCache(this.o.dir, this.now, onErr);
      const signer = this.signer;
      // Addresses on local test ports are read from the file only in a sandbox.
      this.trust.sandbox = this.o.sandbox;
      if (this.sealed) {
        // Only the seal of the pair proves its address. The role seal binds the key and login, never the address, so it
        // never stands in for a pair seal that is missing or does not match: such a pair waits for the code comparison.
        this.trust.sealer = { seal: (p) => sealPair(signer, p, this.now()), check: (p) => pairSealCheck(signer, p) };
        this.trust.appOnly = true;
        // A link written into links.json by hand is never read (its seal binds its id, hash and times).
        const linkPayload = (l: LinkRecord) => canonicalJson({ d: "modularos-invite-link-v1", selfKeyId: signer.keyId(), id: l.id, hash: l.hash,
          createdAt: l.createdAt, expiresAt: l.expiresAt });
        this.trust.linkSealer = {
          seal: async (l) => Buffer.from(await signer.sign(Buffer.from(linkPayload(l), "utf8"))).toString("base64url"),
          check: (l) => verifyP256(signer.publicJwk(), linkPayload(l), l.seal),
        };
      }
      await Promise.all([
        this.trust.load(this.sealed ? (p) => ownGrantValid(signer, p) : undefined),
        this.store.load(this.sealed ? (c) => ownControlSealValid(signer, c.ownControlSeal) : undefined, { reviewOff: this.beta }),
        this.nonces.load()]);
      this.journal = new MpJournal(this.o.dir, this.now);
      this.handler = new MultiplayerRequestHandler({ store: this.store, journal: this.journal, card: () => this.card(), now: this.now,
        onInbound: (t) => this.events.onInbound?.(t), onOwnPrompt: (t) => this.events.onOwnPrompt?.(t),
        onCanceled: (b, a) => this.events.onCanceled?.(b, a),
        share: (t) => ({ answer: this.answerShareable(t), decline: this.declineShareable(t) }), shown: (t) => this.unsavedInbound(t.id) ?? t });
      const live = this.o.liveView !== false;
      const lt = this.o.liveTimings ?? {};
      if (live) {
        this.hub = new LiveHub({ signer: this.signer, store: this.store, trust: this.trust, journal: this.journal, now: this.now, log: this.log,
          ...(lt.hbMs ? { hbMs: lt.hbMs } : {}), ...(lt.connMaxMs ? { connMaxMs: lt.connMaxMs } : {}) });
        const hub = this.hub;
        this.store.onInboundChange = (t) => hub.onTaskChange(t);
      }
      this.trust.onChange = () => { this.hub?.revalidate(); this.trustLowered(); };
      this.gate = new PeerGate({ live: this.hub, port: this.o.peerPort, signer: this.signer, trust: this.trust, nonces: this.nonces, handler: this.handler,
        card: () => this.card(), config: () => this.store.config(), sandbox: this.o.sandbox, now: this.now, log: this.log,
        ownReady: () => this.ownReady, ownRole: (p) => this.ownRoleValid(p), ownControl: () => this.ownControlOn,
        selfLogin: () => this.selfLogin, ownAgents: () => this.ownAgents?.() ?? [], beta: () => this.beta, agentRequests: () => this.agentRequests,
        recordInvite: (input) => this.recordInvite(input), completeInvite: (id, login, key, inv, ver) => this.completeInvite(id, login, key, inv, ver),
        onPeerEvent: (ev, p) => { void this.journal.append({ ev: `peer.${ev}`, side: "peer", peer: { login: p.login, displayName: p.displayName } }); this.events.onPeer?.(ev, p); } });
      this.client = new PeerClient({ signer: this.signer, now: this.now, ...(this.o.connect ? { connect: this.o.connect } : {}) });
      this.runner = new OutboxRunner({ store: this.store, trust: this.trust, client: this.client, journal: this.journal, now: this.now, log: this.log,
        onUpdate: (t) => { this.events.onOutboundUpdate?.(t); this.watcher?.sync(); }, repair: (p) => this.offerKey(p), active: () => this.enabled });
      if (live) {
        this.watcher = new LiveWatcher({ store: this.store, trust: this.trust, client: this.client, journal: this.journal, now: this.now, log: this.log,
          poke: (id) => this.runner.wake(id), ...(lt.silenceMs ? { silenceMs: lt.silenceMs } : {}), ...(lt.reconnectMs ? { reconnectMs: lt.reconnectMs } : {}) });
      }
      if (this.retired) {
        const kind = this.retired;
        void this.journal.append(kind === "failed" ? { ev: "identity.file-retire-failed", side: "peer" }
          : { ev: "identity.file-retired", side: "peer", content: { reason: kind } });
      }
      this.recover();
    })();
    // A failed start is not remembered: once its cause is gone the next frame builds everything again (the entrance
    // opens only after a start that succeeded).
    this.ready = run;
    run.catch(() => { if (this.ready === run) this.ready = null; });
    return run;
  }

  /** Restart rules (plan §6.3) for what the core owns: an approved request without a confirmed hand-off to the
   *  agent is FAILED (`not-confirmed` once its prompt went to a session, else `recipient-restarted`; never send twice); a request of a pair that no longer exists is
   *  closed; content read from disk without the seal of the gesture never leaves (sealed cores). Every outgoing task
   *  not yet ended is checked (its seal binds the session an answer may go to, `returnTo`): without a valid seal it
   *  ends `failed`, reason `unsealed`; an answer waiting for its hand-off stays a card. */
  private recover(): void {
    for (const t of this.store.listInbound()) {
      if (t.state === "allowed") {
        // A prompt already handed to a session may be in its terminal: the sender reads "not confirmed", not a
        // restart that implies nothing happened. A Codex task has its own restart rule (`codex-exec.ts`).
        const reached = !!t.handedOffAt && t.executor?.kind !== "codex-task";
        this.store.updateInbound(t.id, { state: "failed", reason: reached ? "not-confirmed" : "recipient-restarted" }, { expectState: "allowed" });
      } else if (!INBOUND_TERMINAL.has(t.state) && !this.trust.byId(t.peerId)) {
        this.closeInbound(t, "pair-removed");
      }
      if (this.sealed && t.answer && !this.contentValid({ taskId: t.id, peerId: t.peerId, field: "answer", hash: sha256hex(t.answer.text) }, t.answerSeal)) this.unsealedIn.add(`a:${t.id}`);
      if (this.sealed && t.declineText && !this.contentValid({ taskId: t.id, peerId: t.peerId, field: "decline", hash: sha256hex(t.declineText) }, t.declineSeal)) this.unsealedIn.add(`d:${t.id}`);
    }
    if (this.sealed) {
      for (const t of this.store.listOutbound()) {
        const waiting = t.state === "answered" && t.delivery === "pending";
        if ((OUTBOUND_TERMINAL.has(t.state) && !waiting) || this.contentValid(this.outSubject(t), t.seal)) continue;
        if (waiting) this.store.updateOutbound(t.id, { delivery: "card-only" });
        else this.store.updateOutbound(t.id, { state: "failed", failReason: "unsealed", statusAt: { ...t.statusAt, failed: this.now() } }, { expectState: t.state });
      }
    }
  }

  private contentValid(c: ContentSubject, seal: unknown): boolean {
    return !!this.signer && contentSealValid(this.signer, c, seal as never);
  }

  /** What the seal of an outgoing task binds: its id, pair, the exact content (kind, quote, attachment, chain) and the
   *  session an answer may be typed into (`returnTo`). */
  outSubject(t: Pick<OutboundTask, "id" | "peerId" | "kind" | "quote" | "attachment" | "depth" | "parentLogin" | "returnTo">): ContentSubject {
    // The attachment is bound by its text, not by the hash stored next to it.
    const attachment = t.attachment ? { ...t.attachment, sha256: sha256hex(t.attachment.text) } : null;
    const content = outContent({ ...t, attachment });
    return { taskId: t.id, peerId: t.peerId, field: "quote", hash: canonicalHash(t.returnTo ? { content, returnTo: t.returnTo } : content) };
  }

  /** Seals a text this service writes for the other side: at the human's gesture, or when the agent's answer is saved
   *  (sealed cores; null otherwise). The seal says that this service wrote it, so a copy edited on disk never leaves. */
  async sealText(taskId: string, peerId: string, field: "answer" | "decline", text: string): Promise<{ v: 1; sealedAt: number; sig: string } | null> {
    return this.sealed ? sealContent(this.signer, { taskId, peerId, field, hash: sha256hex(text) }, this.now()) : null;
  }

  /** Holds the copy of an inbound task as it is on disk, right after it was lowered in memory (`stop`). */
  holdInbound(before: InboundTask): void { this.heldInbound.set(before.id, { before, mark: this.store.mark("inbox") }); }
  /** The held copy while the lowering is not on disk yet; null once any later write of inbox.json carried it. */
  unsavedInbound(id: string): InboundTask | null {
    const h = this.heldInbound.get(id);
    return h && this.store.savedMark("inbox") <= h.mark ? h.before : null;
  }

  /** The answer / decline reason of an inbound task may be handed to the other side (false = read without its seal). */
  answerShareable(t: InboundTask): boolean { return !this.unsealedIn.has(`a:${t.id}`); }
  declineShareable(t: InboundTask): boolean { return !this.unsealedIn.has(`d:${t.id}`); }

  /** Closes a request of a pair that lost trust (removed, or its key replaced): nothing more can be done with it here
   *  and the other side reads it as rejected; an answer not yet read is withheld. */
  closeInbound(t: InboundTask, why: "pair-removed" | "key-changed"): void {
    try {
      if (t.state === "received" || t.state === "answering" || t.state === "answer-ready") {
        this.store.updateInbound(t.id, { state: "declined", reason: why, declineText: null }, { expectState: t.state });
      } else if (t.state === "allowed" || t.state === "working") {
        this.store.updateInbound(t.id, { state: "failed", reason: why }, { expectState: t.state });
        // A prompt that may be in a session's terminal: its turn is interrupted (a Codex task stops by itself).
        if (t.executor?.kind !== "codex-task" && (t.state === "working" || t.handedOffAt)) {
          try { this.events.onClosed?.(t); } catch { /* listener */ }
        }
      } else if (t.state === "answered" && !t.answerReadAt && why === "key-changed") {
        this.store.updateInbound(t.id, { withheld: "key-changed" });
      }
    } catch { /* raced */ }
  }

  get sandbox(): boolean { return this.o.sandbox; }
  /** The core's clock (a link is checked for expiry against it). */
  nowMs(): number { return this.now(); }
  /** The role `own` may exist at all: `"file-ok"` (tests), or the installation key came from the app. A test signer
   *  with `"supervisor-only"` does not count (it keeps both refusals, 409 `own-needs-stage-2` and 403 `own-off`). */
  get ownReady(): boolean { return this.keyPolicy === "file-ok" || this.appSigner !== null; }
  /** Seals and the app-only guard apply (never with `"file-ok"`). */
  get sealed(): boolean { return this.keyPolicy === "supervisor-only"; }
  /** The pair has the role `own` and (when sealed) a valid seal of this installation key for its current key. */
  ownRoleValid(p: PeerRecord): boolean {
    if (p.role !== "own") return false;
    return !this.sealed || (!!this.signer && ownGrantValid(this.signer, p));
  }
  /** The switch `ownControl` is on and (when sealed) carries a valid seal of this installation key. */
  get ownControlOn(): boolean {
    const c = this.store?.config();
    if (c?.ownControl !== true) return false;
    return !this.sealed || (!!this.signer && ownControlSealValid(this.signer, c.ownControlSeal));
  }

  /** Gives the role `own` (sealed with the installation key when seals apply). */
  grantOwn(a: HumanApproval, peerId: string, keyId: string): Promise<PeerRecord> {
    const signer = this.signer;
    return this.trust.grantOwn(a, peerId, keyId, this.selfLogin, this.sealed ? (p) => sealOwnGrant(signer, p, this.now()) : undefined);
  }

  /** Settings from the local route. Lowering (`acceptRequests:false`, `ownControl:false`, `reviewAnswers`) takes effect
   *  at once; raising (`acceptRequests:true`, `ownControl:true`) counts only once it is on disk (PersistError otherwise,
   *  nothing raised). `ownControl:true` is sealed with the installation key when seals apply. */
  async setConfig(patch: Partial<Pick<MpConfig, "acceptRequests" | "reviewAnswers" | "ownControl">>): Promise<MpConfig> {
    const raise: Partial<Pick<MpConfig, "acceptRequests" | "ownControl" | "ownControlSeal">> = {};
    const lower: Partial<Pick<MpConfig, "acceptRequests" | "reviewAnswers" | "ownControl">> = {};
    for (const [k, v] of Object.entries(patch) as [keyof typeof patch, boolean][]) {
      if (v === true && (k === "acceptRequests" || k === "ownControl")) raise[k] = true;
      else if (v !== undefined) lower[k] = v;
    }
    if (Object.keys(lower).length) this.store.setConfig(lower);
    if (lower.acceptRequests === false) this.lowered("not-accepting");
    if (lower.ownControl === false) this.trustLowered();
    if (!Object.keys(raise).length) return this.store.config();
    if (raise.ownControl && this.sealed) raise.ownControlSeal = await sealOwnControl(this.signer, this.now());
    return this.store.commitConfig(raise);
  }
  get enabled(): boolean { return this.frame?.enabled === true; }
  get selfAddress(): string | null { return this.frame?.selfAddress ?? null; }
  get displayName(): string { return this.frame?.displayName ?? "modularOS"; }
  /** Tailscale login of this Mac from the supervisor frame (stage 1c); null = the role `own` is impossible. */
  get selfLogin(): string | null { return this.frame?.selfLogin ?? null; }
  get gateStatus(): PeerGateStatus { return this.gate?.status ?? "off"; }

  /** Supervisor frame (raw object after JSON.parse); bad shape = ignored. Frames apply one after another: opening the
   *  entrance waits for the socket, and a later "off" must not finish before an earlier "on" (the last intent wins). */
  acceptFrame(raw: Record<string, unknown>): Promise<boolean> {
    const run = this.frames.then(() => this.applyFrame(raw));
    this.frames = run.catch(() => undefined);
    return run;
  }
  private frames: Promise<unknown> = Promise.resolve();

  private async applyFrame(raw: Record<string, unknown>): Promise<boolean> {
    const f = parseMultiplayerFrame(raw, { sandbox: this.o.sandbox });
    if (!f) { this.log("mp.frame.bad"); return false; }
    if (this.frame && f.n <= this.frame.n) { this.log("mp.frame.stale"); return false; }
    if (!this.ready && !this.hasKey) {
      // No key from the app: the feature stays off whatever the frame says (routes 404, nothing on disk).
      if (f.enabled) this.log("mp.no-key");
      this.frame = { ...f, enabled: false };
      this.log("mp.state", { enabled: false, gate: this.gateStatus });
      return true;
    }
    await this.init();
    this.frame = f;
    if (f.enabled) {
      this.watcher?.resume();
      await this.gate.open(f.selfAddress);
      if (!this.runner.running && this.o.tickMs !== 0) this.runner.start(this.o.tickMs ?? RUNNER_TICK_MS);
      try { this.events.onEnabled?.(); } catch { /* listener */ }
      if (!this.sweep && this.o.tickMs !== 0) {
        this.sweep = setInterval(() => { void this.tickExtras(); }, this.o.tickMs ?? RUNNER_TICK_MS);
        this.sweep.unref?.();
      }
    } else {
      this.lowered("disabled");
      // Switching off is a lowering of trust: links made here stop working, also after switching on again.
      await this.dropOpenLinks();
      await this.disable();
    }
    this.log("mp.state", { enabled: f.enabled, gate: this.gate.status });
    return true;
  }

  /** Stops that a lowering started, until each has an outcome (tests wait on it; the lowering itself counts at once). */
  lowering: Promise<unknown> = Promise.resolve();
  private lowered(why: "not-accepting" | "disabled"): void {
    const run = this.events.onLowered?.(why);
    if (run) this.lowering = Promise.all([this.lowering, run.catch(() => undefined)]);
  }
  private trustLowered(): void {
    const run = this.events.onTrustLowered?.();
    if (run) this.lowering = Promise.all([this.lowering, run.catch(() => undefined)]);
  }

  /** An approved request may still go to (or keep working in) a session of this Mac: its pair exists and is trusted;
   *  a person's request needs the pair not paused, a prompt from another Mac of ours (`own-prompt`) needs the pair
   *  active, its role `own`, the switch `ownControl` on and the login of this Mac, as the gate does on arrival.
   *  Checked right before every hand-off and whenever trust may have gone down. */
  inboundPermitted(t: InboundTask): boolean {
    const p = this.trust?.byId(t.peerId);
    if (!p || p.untrusted || !p.key) return false;
    if (t.kind !== "own-prompt") return p.state === "active" || (p.state === "key-changed" && (p.keyChangedFrom ?? "active") === "active");
    return p.state === "active" && this.ownRoleValid(p) && this.ownControlOn && !!this.selfLogin && p.login === this.selfLogin;
  }

  private async disable(): Promise<void> {
    this.runner?.stop();
    this.watcher?.stopAll();
    this.hub?.closeAll();
    if (this.sweep) clearInterval(this.sweep);
    this.sweep = null;
    await this.gate?.close();
  }

  /** One manual step (tests and timers): sender queue, expiry of waiting requests, owed pairing messages. */
  async tick(): Promise<void> {
    if (!this.enabled) return;
    await this.runner.tick();
    await this.tickExtras();
  }

  private async tickExtras(): Promise<void> {
    if (!this.enabled) return;
    this.watcher?.sync();
    for (const t of this.store.listInbound()) {
      if (t.state === "received" || t.state === "answering") { try { this.handler.expireIfDue(t); } catch { /* raced */ } }
    }
    await this.owed();
  }

  /** Owed pairing messages that failed: when each may be tried again and the pause before that (memory only; a
   *  restart tries at once). */
  private readonly owedNext = new Map<string, { at: number; wait: number }>();
  private owing: Promise<void> | null = null;
  /** Why the last try of an owed message failed (memory only, by the same key): what a second paste of a link says. */
  private readonly owedWhy = new Map<string, "unreachable" | "clock-skew">();
  /** Owed messages on the way now (same keys): a route and the owed pass never send two copies at once. */
  private readonly sending = new Set<string>();

  /** One owed message sent while no other copy of it is on the way; its outcome is remembered for a later paste. */
  private async sendOnce<R extends string>(key: string, send: () => Promise<R>): Promise<R> {
    this.sending.add(key);
    try {
      const r = await send();
      if (r === "unreachable" || r === "clock-skew") this.owedWhy.set(key, r as "unreachable" | "clock-skew");
      else this.owedWhy.delete(key);
      return r;
    } finally { this.sending.delete(key); }
  }

  /** Pairing messages we owe the other Mac (kept in the pair record, so a restart retries them too). One pass at a
   *  time: a timer tick while a pass waits on the network joins that pass. */
  private owed(): Promise<void> {
    this.owing ??= this.owedPass().finally(() => { this.owing = null; });
    return this.owing;
  }

  /** One owed message: skipped until its next try; each failure doubles the pause, up to RETRY_MAX_MS. */
  private async owedTry(key: string, send: () => Promise<string>): Promise<boolean> {
    const b = this.owedNext.get(key);
    if ((b && this.now() < b.at) || this.sending.has(key)) return false;
    if ((await this.sendOnce(key, send)) === "ok") { this.owedNext.delete(key); return true; }
    const wait = b ? Math.min(b.wait * 2, RETRY_MAX_MS) : OWED_RETRY_FIRST_MS;
    this.owedNext.set(key, { at: this.now() + wait, wait });
    return false;
  }

  private async owedPass(): Promise<void> {
    try { await this.owedSend(); } finally { this.owedPrune(); }
  }

  /** Pauses are kept only for messages still owed: a debt that expired, was paid or whose pair is gone drops its entry. */
  private owedPrune(): void {
    for (const key of [...this.owedNext.keys()]) {
      const sep = key.indexOf(":");
      const p = this.trust.byId(key.slice(sep + 1));
      const owes = key.slice(0, sep) === "accept" ? p?.owedAcceptUntil : p?.owedInviteUntil;
      if (!owes) this.owedNext.delete(key);
    }
    for (const key of [...this.owedWhy.keys()]) {
      const sep = key.indexOf(":");
      const p = this.trust.byId(key.slice(sep + 1));
      if (!(key.slice(0, sep) === "accept" ? p?.owedAcceptUntil : p?.owedInviteUntil)) this.owedWhy.delete(key);
    }
  }

  private async owedSend(): Promise<void> {
    const now = this.now();
    // Each pair is read again before its message: a send to another pair may wait on the network meanwhile, and the
    // feature may be switched off then (nothing more goes out). A pair read without its seal gets nothing: its
    // address is not proven.
    for (const { peerId } of this.trust.list()) {
      if (!this.enabled) return;
      const p = this.trust.byId(peerId);
      if (!p || p.untrusted) continue;
      if (p.owedAcceptUntil) {
        if (now > p.owedAcceptUntil || !p.key || (p.state !== "active" && p.state !== "paused")) this.trust.setOwed(p.peerId, { owedAcceptUntil: null });
        else if (await this.owedTry(`accept:${p.peerId}`, () => this.sendAccept(p.peerId))) this.trust.setOwed(p.peerId, { owedAcceptUntil: null });
      }
      const q = this.trust.byId(peerId);
      if (!this.enabled) return;
      if (q?.owedInviteUntil && !q.untrusted) {
        // An invite made by a link is sent again only while this process still holds its secret (never on disk).
        if (now > q.owedInviteUntil || q.state !== "invited-out" || (q.viaLink === true && !this.joinSecrets.has(peerId))) this.trust.setOwed(peerId, { owedInviteUntil: null });
        else if (q.viaLink === true) {
          // A refusal of the link ends the invite here: the secret is forgotten and never sent again.
          if (await this.owedTry(`invite:${peerId}`, async () => {
            const r = await this.sendPair(q);
            if (r !== "ok" && r !== "clock-skew" && r !== "unreachable") await this.endLinkInvite(q, r);
            return r;
          })) {
            this.joinSecrets.delete(peerId);
            this.trust.setOwed(peerId, { owedInviteUntil: null });
          }
        } else if (await this.owedTry(`invite:${peerId}`, () => this.sendInvite(q))) this.trust.setOwed(peerId, { owedInviteUntil: null });
      }
    }
  }

  card(): AgentCard {
    const url = `${this.selfAddress ?? "http://127.0.0.1"}${A2A_BASE_PATH}`;
    // The beta announces to another person only what has a screen: no live view, no stream, no diff input. A prompt
    // from another Mac of ours still has its live view (the own-control extension says so).
    const live = this.hub !== null && !this.beta;
    return {
      name: "modularOS Multiplayer",
      description: "Requests between people who paired their modularOS on the same Tailscale network.",
      version: this.o.version, provider: undefined,
      supportedInterfaces: [{ url, protocolBinding: "HTTP+JSON", protocolVersion: A2A_VERSION, tenant: "" }],
      capabilities: { streaming: live, pushNotifications: false, extendedAgentCard: false, extensions: [
        { uri: EXT_MP, required: true, description: live
          ? "Request kind, sender quote, approval and timing; live view events (signed per event) on the task stream."
          : "Request kind, sender quote, approval and timing.", params: undefined },
        { uri: EXT_SIG, required: true, description: "Authentication: an RFC 9421 request signature with a P-256 key pinned at pairing, sent through the Tailscale network (tailscale serve adds the caller identity). Unsigned requests are refused.", params: undefined },
        { uri: EXT_OWN, required: false, description: `A prompt from another Mac of the same person (same login, pinned key, role given by a human on this Mac). Required on such a message; never used between people.${
          this.hub && this.beta ? " Its live view events (signed per event) are read with tasks/{id}:subscribe." : ""}`, params: undefined },
      ] },
      // Authentication is not one of the A2A security schemes (it is not mTLS, an API key, OAuth or an
      // Authorization header): the tailnet identity added by `tailscale serve` plus the required request-signature
      // extension. Declaring a scheme here would misdescribe it, so none is declared.
      securitySchemes: {},
      securityRequirements: [],
      defaultInputModes: this.beta ? ["text/plain"] : ["text/plain", "text/x-diff"],
      defaultOutputModes: ["text/plain"],
      skills: [
        { id: "ask-person", name: "Ask the person", description: "A question answered by the person.", tags: ["multiplayer"], examples: [], inputModes: [], outputModes: [], securityRequirements: [] },
        ...(this.agentRequests ? [
          { id: "ask-agent", name: "Ask their agent", description: "Approved once by the person, then handled by an agent they choose.", tags: ["multiplayer"], examples: [], inputModes: [], outputModes: [], securityRequirements: [] },
        ] : []),
        ...(this.beta ? [] : [
          { id: "review-attachment", name: "Review a file or diff", description: "One text file or diff, approved once.", tags: ["multiplayer"], examples: [], inputModes: [], outputModes: [], securityRequirements: [] },
        ]),
      ],
      signatures: [],
    } as AgentCard;
  }

  status(): object {
    const cfg = this.store?.config();
    const inbox = this.store?.listInbound() ?? [];
    const outbox = this.store?.listOutbound() ?? [];
    return {
      enabled: this.enabled, listening: this.gateStatus === "listening", gate: this.gateStatus, selfAddress: this.selfAddress,
      keyId: this.signer?.keyId() ?? null, words: this.signer ? keyWords(this.signer.publicJwk()) : null,
      acceptRequests: cfg?.acceptRequests ?? true, reviewAnswers: cfg?.reviewAnswers ?? false, ownControl: this.store ? this.ownControlOn : false,
      selfLogin: this.selfLogin,
      counts: { peers: this.trust?.list().length ?? 0, inbox: inbox.length, outbox: outbox.length },
    };
  }

  /** Secrets of links this Mac joined with, by the pair they made (memory only; a resend after a lost answer carries
   *  it again, a restart forgets it and the invite is not sent again). */
  private readonly joinSecrets = new Map<string, string>();

  peerView(p: PeerRecord): object {
    // A record read without its seal is shown as waiting for the code comparison (the app offers "confirm" or "remove").
    return { peerId: p.peerId, login: p.login, displayName: p.displayName, address: p.address, state: p.untrusted ? "unconfirmed" : p.state, keyId: p.keyId,
      words: p.key ? keyWords(p.key) : null, candidateKeyId: p.candidateKeyId ?? null, candidateWords: p.candidateKey ? keyWords(p.candidateKey) : null,
      alwaysOpenQuestions: p.alwaysOpenQuestions, createdAt: p.createdAt, updatedAt: p.updatedAt, version: p.peerVersion ?? null,
      pausedBy: p.pausedBy ?? null,
      // Why a pair waits for the code comparison although it was paired before (`update` / `check`; null otherwise).
      untrustedBy: p.untrusted ? (p.untrustedBy ?? "check") : null,
      // Stage 1c: another Mac of this login ("A new Mac claims to be yours" while invited-in) and its role here.
      role: this.ownRoleValid(p) ? "own" : "person", sameLogin: !!this.selfLogin && p.login === this.selfLogin,
      // Started from an invite link (never the link or its secret); joined by a link but answered with another key.
      ...(p.viaLink === true ? { viaLink: true } : {}), ...(p.linkKeyMismatch === true ? { linkKeyMismatch: true } : {}),
      ...(p.state === "invited-in" && !!this.selfLogin && p.login === this.selfLogin ? { notice: "A new Mac claims to be yours." } : {}) };
  }

  private pairBody(inviteId: string, link?: string): object {
    return { v: 1, displayName: this.displayName, address: this.selfAddress, key: this.signer.publicJwk(), invite: inviteId, version: this.o.version,
      ...(link ? { link } : {}) };
  }

  /** One journal line for a change of trust: the event, the pair and who made it (never content). */
  journalPeer(ev: string, p: Pick<PeerRecord, "login" | "displayName"> | null, caller?: JournalEvent["caller"]): void {
    void this.journal.append({ ev, side: "peer", peer: p ? { login: p.login, displayName: p.displayName } : null, ...(caller ? { caller } : {}) });
  }

  // ── pairing (local routes call these with a HumanApproval; raising trust is on disk before it counts) ──

  async invite(a: HumanApproval, input: { address: string; displayName: string }, caller?: JournalEvent["caller"]): Promise<{ peer: PeerRecord; delivered: boolean; hint: string | null }> {
    if (!this.selfAddress) throw new TrustError("bad-state");
    const ch = this.trust.planInvite(a, input);
    ch.next.owedInviteUntil = this.now() + OUTBOX_TTL_MS;
    const p = await this.trust.commit(ch);
    this.journalPeer("peer.invited-out", { login: null, displayName: p.displayName }, caller);
    this.owedNext.delete(`invite:${p.peerId}`);
    const r = await this.sendOnce(`invite:${p.peerId}`, () => this.sendInvite(p));
    if (r === "ok") this.trust.setOwed(p.peerId, { owedInviteUntil: null });
    return { peer: this.trust.byId(p.peerId) ?? p, delivered: r === "ok", hint: r === "ok" ? null : r };
  }

  /** "ok", "clock-skew" (the other Mac refused our time only) or "unreachable". */
  private async sendInvite(p: PeerRecord): Promise<"ok" | "clock-skew" | "unreachable"> {
    const r = await this.sendPair(p);
    if (r === "ok" || r === "clock-skew") return r;
    return "unreachable";
  }

  /** The pair request for an outgoing invite; one made by a link carries its secret. Refusals that end a link invite:
   *  `link-*` (the other Mac spent, lost or never made that link), `not-accepting` (the other Mac takes no new invites
   *  now), `bad-request` (a version that knows links refused the request) and `update-needed` (a version that does not
   *  know links refuses the field with a plain 400; the invite is never sent again without it). */
  private async sendPair(p: PeerRecord): Promise<"ok" | "clock-skew" | "unreachable" | LinkEnd> {
    const link = p.viaLink === true ? this.joinSecrets.get(p.peerId) : undefined;
    if (p.viaLink === true && !link) return "link-invalid";
    const r = await this.client.pair(p.address, this.pairBody(p.inviteId!, link));
    if (r.kind === "ok") return "ok";
    if (r.kind === "refused" && r.error === "clock-skew") return "clock-skew";
    if (link && r.kind === "refused") {
      if (r.error === "link-used" || r.error === "link-expired" || r.error === "link-invalid" || r.error === "not-accepting") return r.error;
      if (r.status === 400) return r.error === LINK_BAD_REQUEST ? "bad-request" : "update-needed";
    }
    return "unreachable";
  }

  /** Link invites that a later try found refused (memory only, newest last): what the app shows instead of a pair that
   *  silently went away. Never the link or its secret. */
  private readonly linkEnds: { displayName: string; address: string; why: LinkEnd; at: number }[] = [];
  linkEnded(): { displayName: string; address: string; why: LinkEnd; at: number }[] {
    const t = this.now();
    return this.linkEnds.filter((e) => t - e.at < OUTBOX_TTL_MS);
  }

  /** A link invite that cannot go on: its secret leaves memory and the outgoing invite is dropped (lowering). */
  private async endLinkInvite(p: PeerRecord, why: LinkEnd): Promise<void> {
    this.joinSecrets.delete(p.peerId);
    await this.trust.dropInvitedOut(p.peerId);
    this.linkEnds.push({ displayName: p.displayName, address: p.address, why, at: this.now() });
    if (this.linkEnds.length > LINK_ENDS_MAX) this.linkEnds.splice(0, this.linkEnds.length - LINK_ENDS_MAX);
    this.log("mp.peer.link-ended", { why });
    void this.journal.append({ ev: "peer.link-ended", side: "peer", peer: { login: null, displayName: p.displayName }, content: { reason: why } });
  }

  /** Every open link made here stops (Multiplayer switched off); a write that fails keeps them stopped in memory. */
  private async dropOpenLinks(): Promise<void> {
    try {
      const n = await this.trust.dropOpenLinks();
      if (n) this.journalPeer("peer.links-revoked", null);
    } catch { this.log("mp.links.not-saved"); }
  }

  // ── invite links ──

  /** A one-time link for one person (human approval `invite-link`, from the app when seals apply). Only its hash is
   *  on disk, before the link is returned. */
  async createLink(a: HumanApproval, caller?: JournalEvent["caller"]): Promise<{ link: string; expiresAt: number }> {
    const address = this.selfAddress;
    if (!address) throw new TrustError("bad-state");
    const { secret, expiresAt } = await this.trust.createLink(a);
    this.journalPeer("peer.link-created", null, caller);
    return { link: encodeInviteLink({ address, displayName: sanitizeDisplayName(this.displayName) ?? "modularOS", keyId: this.signer.keyId(), secret, expiresAt }), expiresAt };
  }

  /** Every open link stops working (lowering). */
  async revokeLinks(a: HumanApproval, caller?: JournalEvent["caller"]): Promise<number> {
    const n = await this.trust.revokeLinks(a);
    this.journalPeer("peer.links-revoked", null, caller);
    return n;
  }

  /** Joins by a link of another Mac: an ordinary invite to the address it names (human approval `invite` for that
   *  address), carrying the link's secret. The pair becomes active without the code comparison only if the other Mac
   *  accepts with the key the link named. A refusal of the link, or a version that does not know links, drops the
   *  invite again and says why (`LinkJoinError`); an unreachable Mac is tried again while this process lives. */
  async join(a: HumanApproval, link: ReturnType<typeof parseInviteLink>, caller?: JournalEvent["caller"]): Promise<JoinOutcome> {
    if (!this.selfAddress) throw new TrustError("bad-state");
    if (link.address === this.selfAddress || link.keyId === this.signer.keyId()) throw new LinkJoinError("own-link");
    const waiting = this.trust.list().find((x) => x.address === link.address);
    if (waiting && waiting.state === "invited-out" && waiting.viaLink === true && !waiting.untrusted) return this.joinAgain(a, waiting.peerId, link);
    const ch = this.trust.planInvite(a, { address: link.address, displayName: link.displayName });
    ch.next.viaLink = true;
    ch.next.owedInviteUntil = Math.min(this.now() + OUTBOX_TTL_MS, link.expiresAt);
    const p = await this.trust.commit(ch);
    this.trust.expectKey(p.peerId, link.keyId);
    this.joinSecrets.set(p.peerId, link.secret);
    this.journalPeer("peer.joined-link", { login: null, displayName: p.displayName }, caller);
    return this.joinSend(p);
  }

  /** One try of a link invite for a route (no other copy on the way): delivered, waiting with the reason, or ended. */
  private async joinSend(p: PeerRecord, already?: true): Promise<JoinOutcome> {
    const key = `invite:${p.peerId}`;
    this.owedNext.delete(key);
    const r = await this.sendOnce(key, () => this.sendPair(p));
    if (r === "ok") {
      this.joinSecrets.delete(p.peerId);
      this.trust.setOwed(p.peerId, { owedInviteUntil: null });
      return { peer: this.trust.byId(p.peerId) ?? p, delivered: true, hint: null, ...(already ? { already } : {}) };
    }
    if (r === "clock-skew" || r === "unreachable") return { peer: this.trust.byId(p.peerId) ?? p, delivered: false, hint: r, ...(already ? { already } : {}) };
    this.joinSecrets.delete(p.peerId);
    await this.trust.dropInvitedOut(p.peerId);
    throw new LinkJoinError(r);
  }

  /** The link of a Mac our invite already waits for, pasted again: the same pair, never a second one (human approval
   *  `invite` for that address, as a first paste). While this process holds the secret the tries go on as they are (the
   *  next one at the next tick) and the answer says how the last one went; without it (a restart forgot it, or the
   *  invite was delivered) the secret is taken from this link once more and sent now, which the other Mac answers as
   *  before when it already has our invite. */
  private async joinAgain(a: HumanApproval, peerId: string, link: ReturnType<typeof parseInviteLink>): Promise<JoinOutcome> {
    if (!(a instanceof HumanApproval) || (this.trust.appOnly && APP_ONLY_ACTIONS.has("invite") && !a.fromApp)
      || !a.consume("invite", link.address, this.now())) throw new TrustError("no-approval");
    const p = this.trust.byId(peerId)!;
    const key = `invite:${peerId}`;
    if (this.joinSecrets.has(peerId) || this.sending.has(key)) {
      this.owedNext.delete(key);
      return { peer: p, delivered: false, hint: this.owedWhy.get(key) ?? null, already: true };
    }
    this.joinSecrets.set(peerId, link.secret);
    if (!this.trust.expectedKey(peerId)) this.trust.expectKey(peerId, link.keyId);
    this.trust.setOwed(peerId, { owedInviteUntil: Math.min(this.now() + OUTBOX_TTL_MS, link.expiresAt) });
    return this.joinSend(this.trust.byId(peerId) ?? p, true);
  }

  async accept(a: HumanApproval, peerId: string, keyId: string, caller?: JournalEvent["caller"]): Promise<{ peer: PeerRecord; delivered: boolean }> {
    const ch = this.trust.planAccept(a, peerId, keyId);
    ch.next.owedAcceptUntil = this.now() + OUTBOX_TTL_MS;
    const p = await this.trust.commit(ch);
    this.journalPeer("peer.accepted", p, caller);
    this.owedNext.delete(`accept:${peerId}`);
    const r = await this.sendOnce(`accept:${peerId}`, () => this.sendAccept(peerId));
    if (r === "ok") this.trust.setOwed(peerId, { owedAcceptUntil: null });
    return { peer: this.trust.byId(peerId) ?? p, delivered: r === "ok" };
  }

  private async sendAccept(peerId: string): Promise<"ok" | "clock-skew" | "unreachable"> {
    const p = this.trust.byId(peerId);
    if (!p || !p.key || !p.inviteId || !this.selfAddress) return "unreachable";
    const r = await this.client.pairAccept(p.address, p.key, this.pairBody(p.inviteId));
    if (r.kind === "ok") return "ok";
    return r.kind === "refused" && r.error === "clock-skew" ? "clock-skew" : "unreachable";
  }

  /** The inviting side compared the code of the person who accepted (state `unconfirmed`, or a record read without its seal). */
  async confirmPair(a: HumanApproval, peerId: string, keyId: string, caller?: JournalEvent["caller"]): Promise<PeerRecord> {
    const p = await this.trust.commit(this.trust.planConfirmPair(a, peerId, keyId));
    this.journalPeer("peer.confirmed", p, caller);
    this.runner?.wakePeer(peerId);
    return p;
  }

  /** A new key of a pair: its open requests and answers not yet read are closed first (the new key never reads what
   *  was asked with the old one), then the key is trusted once it is on disk. */
  async confirmKey(a: HumanApproval, peerId: string, keyId: string, caller?: JournalEvent["caller"]): Promise<PeerRecord> {
    const ch = this.trust.planConfirmKey(a, peerId, keyId);
    for (const t of this.store.listInbound()) if (t.peerId === peerId) this.closeInbound(t, "key-changed");
    await this.store.persistInbox();
    const p = await this.trust.commit(ch);
    this.journalPeer("peer.key-confirmed", p, caller);
    return p;
  }

  async resume(a: HumanApproval, peerId: string, caller?: JournalEvent["caller"]): Promise<PeerRecord> {
    const p = await this.trust.commit(this.trust.planSetState(a, peerId, "active"));
    this.journalPeer("peer.resumed", p, caller);
    return p;
  }

  /** Removing a pair closes its open requests in the same step (pair-removed); both files are on disk before 200. */
  async removePair(a: HumanApproval, peerId: string, caller?: JournalEvent["caller"]): Promise<void> {
    const p = this.trust.byId(peerId);
    if (!p) throw new TrustError("unknown-peer");
    const ev = p.state === "invited-in" && a?.action === "decline" ? "peer.declined" : "peer.removed";
    this.trust.remove(a, peerId);
    // A link invite removed here is never sent again: its secret leaves memory with the pair.
    this.joinSecrets.delete(peerId);
    for (const t of this.store.listInbound()) if (t.peerId === peerId) this.closeInbound(t, "pair-removed");
    this.journalPeer(ev, p, caller);
    await Promise.all([this.store.persistInbox(), this.trust.persist()]);
  }

  /** Gate: an incoming invite, on disk before 202 (`viaLink`: it spent a link made here). */
  async recordInvite(input: { login: string; displayName: string; address: string; key: import("./types").JwkP256; inviteId: string; version: string | null; viaLink?: boolean }): Promise<PeerRecord> {
    return this.trust.commit(this.trust.planIncomingInvite(input));
  }

  /** Gate: the other Mac accepted our invite, on disk before 200; it waits for the code comparison here (sealed cores:
   *  whatever login it claims). */
  async completeInvite(peerId: string, login: string, key: import("./types").JwkP256, inviteId: string, version: string | null): Promise<PeerRecord> {
    return this.trust.commit(this.trust.planCompleteOutgoing(peerId, login, key, inviteId, { selfLogin: this.selfLogin, version }));
  }

  /** After a key-changed answer: offer our current key with a fresh pairing request (their person confirms it). */
  private async offerKey(p: PeerRecord): Promise<void> {
    if (!this.selfAddress || !this.enabled || p.untrusted) return;
    await this.client.pair(p.address, this.pairBody(randomBytes(16).toString("base64url")));
  }

  // ── sender (the flow package adds preview/send on top) ──

  /** A new outgoing task in memory (the write follows in the background). An own-prompt (stage 1c) needs a one-time
   *  `HumanApproval("own-send")` for that pair, a pair of this Mac's own login and no chain: no agent, chain or other
   *  code path can create one. */
  enqueueOutbound(input: NewOutbound, approval?: HumanApproval | null): OutboundTask {
    const t = this.buildOutbound(input, approval);
    this.store.createOutbound(t);
    this.journalOut(t);
    return t;
  }

  /** A new outgoing task from the human's gesture: sealed (sealed cores), written, and only then in the queue. A failed
   *  write throws PersistError and nothing is queued or sent. */
  async createOutbound(input: NewOutbound, approval?: HumanApproval | null): Promise<OutboundTask> {
    const t = this.buildOutbound(input, approval);
    if (this.sealed) t.seal = await sealContent(this.signer, this.outSubject(t), this.now());
    const saved = await this.store.createOutboundDurable(t);
    this.journalOut(saved);
    return saved;
  }

  private journalOut(t: OutboundTask): void {
    const peer = this.trust.byId(t.peerId);
    void this.journal.append({ ev: "out.created", side: "out", taskId: t.id, kind: t.kind, peer: peer ? { login: peer.login, displayName: peer.displayName } : null,
      hashes: { content: t.contentHash }, content: { quote: t.quote, ...(t.attachment ? { attachment: t.attachment.text } : {}) } });
  }

  private buildOutbound(input: NewOutbound, approval?: HumanApproval | null): OutboundTask {
    const now = this.now();
    if (input.kind === "own-prompt") {
      if (!(approval instanceof HumanApproval) || !approval.consume("own-send", input.peerId, now)) throw new OutboundError(403, "no-approval");
      const peer = this.trust.byId(input.peerId);
      if (!peer || !peer.key || !this.selfLogin || peer.login !== this.selfLogin) throw new OutboundError(409, "not-own-mac");
      if ((input.depth ?? 0) > 0 || input.chainParent || input.referenceTaskIds?.length || input.attachment || input.returnTo) throw new OutboundError(409, "own-no-chain");
      if (!input.ownSid) throw new OutboundError(400, "own-sid");
    } else if (input.ownSid) throw new OutboundError(400, "own-sid");
    const t: OutboundTask = {
      id: `mpo_${randomBytes(12).toString("hex")}`, peerId: input.peerId, kind: input.kind, quote: input.quote, attachment: input.attachment,
      contentHash: canonicalHash(outContent({ kind: input.kind, quote: input.quote, attachment: input.attachment, depth: input.depth ?? 0, parentLogin: input.parentLogin ?? null })),
      returnTo: input.returnTo, depth: input.depth ?? 0, chainParent: input.chainParent ?? null, parentLogin: input.parentLogin ?? null, referenceTaskIds: input.referenceTaskIds ?? [],
      state: "queued", heldReason: null, failReason: null, declineText: null, remoteTaskId: null, messageId: newMessageId(), attempts: 0,
      nextAttemptAt: now, pollDelayMs: 0, createdAt: now, lastContactAt: null, statusAt: { sent: now }, answer: null, delivery: null,
      ...(input.kind === "own-prompt" ? { ownSid: input.ownSid } : {}),
      ...(input.returnTo && input.returnName ? { returnName: input.returnName } : {}),
    };
    return t;
  }

  async close(): Promise<void> {
    await this.disable();
    if (this.store) await Promise.all([this.store.flush(), this.trust.flush(), this.nonces.flush(), this.journal.flush()]);
  }

  /** For status lines: remaining decision time of an inbound task. */
  remainingMs(t: InboundTask): number { return Math.max(0, t.decideBy - this.now()); }

  /** For the phone: questions and agent requests from people that wait for a decision here, as the app counts them
   *  (`received`/`answering`, before `decideBy`). Only the pair, its name on this Mac, the kind and the times: never
   *  the text, the login or anything the card shows. Empty while Multiplayer or accepting requests is off. */
  peopleAsks(): PeopleAsk[] {
    if (!this.enabled || !this.store || !this.trust) return [];
    if (this.store.config().acceptRequests !== true) return [];
    const now = this.now();
    const out: PeopleAsk[] = [];
    for (const t of this.store.listInbound()) {
      if (t.kind !== "ask-person" && t.kind !== "ask-agent") continue;
      if (t.state !== "received" && t.state !== "answering") continue;
      if (!(t.decideBy > now)) continue;
      const p = this.trust.byId(t.peerId);
      out.push({ peerId: t.peerId, name: p?.displayName ?? "", kind: t.kind === "ask-agent" ? "agent" : "question",
        deliveredAt: t.deliveredAt, expiresAt: t.decideBy, seen: t.seenAt !== null });
    }
    return out;
  }
  static readonly DECIDE_MS = DECIDE_MS;
}

export type { TrustStore, PeerChange };

/** Joining by a link ended without an invite: the link was spent, expired or unknown there, the other Mac needs an
 *  update, or the link is this Mac's own. */
/** What joining by a link answers: the pair, whether the invite reached the other Mac, why not yet (`unreachable`,
 *  `clock-skew`; the tries go on) and `already` when the link was pasted again for a pair that already waits. */
export interface JoinOutcome { peer: PeerRecord; delivered: boolean; hint: string | null; already?: true }

export class LinkJoinError extends Error {
  constructor(readonly code: LinkEnd | "own-link") { super(code); }
}

/** Why a link invite ended without a pair: the other Mac spent, lost or never made the link, takes no new invites
 *  now, refused the request, or needs an update to know links. */
export type LinkEnd = "link-used" | "link-expired" | "link-invalid" | "not-accepting" | "bad-request" | "update-needed";

/** The content an outgoing task carries, as hashed for `contentHash` and for its seal. */
export function outContent(t: Pick<OutboundTask, "kind" | "quote" | "attachment" | "depth"> & { parentLogin?: string | null }): object {
  return { attachment: t.attachment ? { filename: t.attachment.filename, mediaType: t.attachment.mediaType, sha256: t.attachment.sha256 } : null,
    chain: (t.depth ?? 0) > 0 ? { depth: t.depth, parentLogin: t.parentLogin ?? null } : null, kind: t.kind, quote: t.quote };
}
