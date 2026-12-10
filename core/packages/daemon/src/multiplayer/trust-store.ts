/** Multiplayer: who is trusted (`TrustStore`) and the proof that a human approved a change (`HumanApproval`).
 *
 *  Without a `HumanApproval` the service may only LOWER trust (`markKeyChanged`), drop an unconfirmed key candidate
 *  when the already pinned key is proven to be still in use (`dropKeyCandidate`; this never trusts a new key), or
 *  record an incoming invite that carries no trust (`recordIncomingInvite`, state `invited-in`). Everything that adds or restores trust requires a
 *  one-time approval minted only from a peer-guard verdict `human` (`mintHumanApproval`), bound to (action, subject)
 *  and valid for 30 s. `completeOutgoing` needs the invite id that the human-created outgoing invite stored.
 *
 *  `FileTrustStore` keeps `peers.json` (0600) next to the service; the file is read once at start and only written by
 *  the service afterwards. With seals a record added by hand is read as untrusted, and the seal of a pair also binds its
 *  trust state and `alwaysOpenQuestions`: a pair whose seal is over another state (a pause edited back to active), or
 *  from before states were sealed, is read as paused with questions closed and sealed again that way. A lowering takes
 *  effect at once and is sealed right after; until then the file reads as paused after a restart. */
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { sanitizeJwkP256, type JwkP256 } from "../remote/state-schema";
import {
  FILES, HUMAN_APPROVAL_TTL_MS, INVITE_TTL_MS, LINK_KEEP_MS, LINK_SECRET_BYTES, LINK_TTL_MS, LINKS_OPEN_MAX, PENDING_INVITES_MAX, PENDING_INVITES_PER_LOGIN_MAX,
  OUTBOX_TTL_MS, REMOVED_KEEP_MS, REMOVED_MAX,
} from "./constants";
import { AtomicJsonFile, PersistError, persistCause, readJsonFile } from "./fsx";
import { jwkThumbprint } from "./signature";
import type { ExpectSeal, ExpectSubject, OwnGrant, PairSeal } from "./own-seal";
import { pairTrustOf } from "./own-seal";
import type { PeerRecord, PeerState, RemovalRecord } from "./types";
import { sameLogin, sanitizePeerRecord, sanitizeRemoval } from "./schema";

export type ApprovalAction = "invite" | "accept" | "decline" | "confirm-key" | "remove" | "pause" | "resume" | "always-open" | "settings"
  /** Stage 1c: give a pair the role `own` on this Mac / send one prompt to another Mac of ours. */
  | "own" | "own-send"
  /** The inviting side compares the code of the person who accepted; turning `acceptRequests` on. */
  | "confirm-pair" | "accept-requests"
  /** A one-time invite link (raising: whoever holds it may ask to pair); dropping open links (lowering). */
  | "invite-link" | "revoke-links"
  /** Etap 1: overwrite a pair in place (same pair id, key and history) and ask the other Mac to pair again. */
  | "reconnect";

/** Actions that raise trust: with seals (the real service) only the app process may approve them. Lowering actions
 *  (pause, remove, decline, turning switches off) stay open to any human caller. */
export const APP_ONLY_ACTIONS: ReadonlySet<ApprovalAction> = new Set<ApprovalAction>(
  ["invite", "accept", "confirm-pair", "confirm-key", "resume", "own", "accept-requests", "invite-link", "reconnect"]);

const MINT = Symbol("mint-human-approval");

export class HumanApproval {
  private used = false;
  /** Not constructible outside this module (the symbol is private). `fromApp`: minted for the app process itself. */
  constructor(token: symbol, readonly action: ApprovalAction, readonly subject: string, readonly expiresAt: number, readonly fromApp = false) {
    if (token !== MINT) throw new Error("HumanApproval can only be minted from a human peer-guard verdict");
  }
  /** One-time use for the same (action, subject) before expiry. */
  consume(action: ApprovalAction, subject: string, now: number): boolean {
    if (this.used || action !== this.action || subject !== this.subject || now > this.expiresAt) return false;
    this.used = true;
    return true;
  }
}

/** Only for a request that the peer guard identified as `human` (not agent, not unknown, not a remote device). With
 *  `sealed` (the real service) an action of `APP_ONLY_ACTIONS` is approved only for the app process (`supervisor`). */
export function mintHumanApproval(peer: PeerInfo, action: ApprovalAction, subject: string, now: number, opts: { sealed?: boolean } = {}): HumanApproval | null {
  if (peer.kind !== "human" || peer.remote) return null;
  const fromApp = peer.supervisor === true;
  if (opts.sealed && APP_ONLY_ACTIONS.has(action) && !fromApp) return null;
  return new HumanApproval(MINT, action, subject, now + HUMAN_APPROVAL_TTL_MS, fromApp);
}

export class TrustError extends Error {
  constructor(readonly code: "no-approval" | "unknown-peer" | "bad-state" | "key-mismatch" | "duplicate" | "too-many" | "not-own-login" | "in-progress") { super(code); }
}

/** A pair change computed without touching memory: `next` replaces `rec`, or is added when `rec` is null. `from` is
 *  the state of `rec` when the change was computed (a commit is refused once the pair has moved on). `guard` checks
 *  the conditions on the other pairs (a duplicate key, the limit of waiting invites) and throws TrustError; a commit
 *  runs it again in the write queue, so pairs written meanwhile are counted. A new pair of the same address is held
 *  off by the commit lock. */
export interface PeerChange { rec: PeerRecord | null; next: PeerRecord; from?: PeerState; guard?: () => void }

/** Seals of trusted pairs (the real service): made by the installation key, checked when the file is read. `check`:
 *  `state` = sealed with its current trust state, `pair` = the pair is sealed but not this state, `none` = no seal. */
export interface PairSealer { seal(p: PeerRecord): Promise<PairSeal>; check(p: PeerRecord): "state" | "pair" | "none" }

/** Seals of the key a link named (the real service): made by the installation key over {peerId, inviteId, keyId}
 *  (`own-seal.ts`, `mp.expect.v1`), checked when the file is read. */
export interface ExpectSealer { seal(e: ExpectSubject): Promise<ExpectSeal>; check(e: ExpectSubject, s: ExpectSeal | null | undefined): boolean }

/** States in which a pair carries trust (and, with seals, needs a valid pair seal). */
export const TRUSTED_STATES: ReadonlySet<PeerState> = new Set<PeerState>(["active", "paused", "key-changed"]);

/** An invite link as kept on disk: never the secret, only its sha256. `usedBy` = key id of the pair request that
 *  spent it (a retry of that same request is not a second use). */
export interface LinkRecord { id: string; hash: string; createdAt: number; expiresAt: number; usedAt: number | null; usedBy: string | null; seal?: string;
  /** Etap 5: a link for one Tailscale account (lowercase). Its pair request from that login is accepted here without a
   *  second click (the gesture was making the link for that person). Bound by the seal (second variant). */
  forLogin?: string }
/** What the seal of a link binds (sealed cores): a link written into the file by hand is never read. */
export interface LinkSealer { seal(l: LinkRecord): Promise<string>; check(l: LinkRecord): boolean }
/** Outcome of presenting a link secret at the entrance. `again` = the same request (same key) that spent it. */
export type LinkUse = "ok" | "again" | "invalid" | "used" | "expired";

const LINK_ID_RE = /^lnk_[0-9a-f]{16}$/;
const HASH_RE = /^[0-9a-f]{64}$/;
const safeTime = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
function sanitizeLink(v: unknown): LinkRecord | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  if (typeof o.id !== "string" || !LINK_ID_RE.test(o.id) || typeof o.hash !== "string" || !HASH_RE.test(o.hash)) return null;
  if (!safeTime(o.createdAt) || !safeTime(o.expiresAt) || (o.usedAt !== null && !safeTime(o.usedAt))) return null;
  const usedBy = typeof o.usedBy === "string" && /^[A-Za-z0-9_-]{43}$/.test(o.usedBy) ? o.usedBy : null;
  const forLogin = typeof o.forLogin === "string" && /^[a-z0-9._%+@:-]{1,128}$/.test(o.forLogin) ? o.forLogin : null;
  return { id: o.id, hash: o.hash, createdAt: o.createdAt, expiresAt: o.expiresAt, usedAt: o.usedAt as number | null, usedBy,
    ...(typeof o.seal === "string" ? { seal: o.seal } : {}), ...(forLogin ? { forLogin } : {}) };
}
const sha256 = (s: string): Buffer => createHash("sha256").update(s, "utf8").digest();

export interface TrustStore {
  list(): readonly PeerRecord[];
  byId(peerId: string): PeerRecord | null;
  byLogin(login: string): PeerRecord | null;
  byKeyId(keyId: string): PeerRecord | null;
  /** Every pair of a login (several Macs of one person share a login; the identity of a pair is its key). */
  allByLogin(login: string): PeerRecord[];
  recordIncomingInvite(input: { login: string; displayName: string; address: string; key: JwkP256; inviteId: string; viaLink?: boolean }): PeerRecord;
  /** A pair request presented an invite link secret (see `FileTrustStore.useLink`). */
  useLink(secret: string, keyId: string): Promise<LinkUse>;
  /** Etap 5: the same, with the account the link was made for (null = a link for anyone). */
  useLinkFor?(secret: string, keyId: string): Promise<{ use: LinkUse; forLogin: string | null }>;
  /** `inviteId` (etap 5): the invite of the `pair` request that offered the candidate (answered once it is confirmed). */
  markKeyChanged(peerId: string, candidate: JwkP256, inviteId?: string): PeerRecord | null;
  /** A request verified with the pinned key arrived while a candidate waits: drop the candidate, restore the state
   *  (on disk before it counts; PersistError otherwise). */
  dropKeyCandidate(peerId: string): Promise<PeerRecord | null>;
  invite(a: HumanApproval, input: { displayName: string; address: string }): PeerRecord;
  accept(a: HumanApproval, peerId: string, keyId: string): PeerRecord;
  completeOutgoing(peerId: string, login: string, key: JwkP256, inviteId: string, opts?: { selfLogin?: string | null; version?: string | null }): PeerRecord;
  confirmKey(a: HumanApproval, peerId: string, keyId: string): PeerRecord;
  setState(a: HumanApproval, peerId: string, s: "paused" | "active"): PeerRecord;
  setAlwaysOpen(a: HumanApproval, peerId: string, on: boolean): PeerRecord;
  /** Etap 2: "Always allow" off for a pair (lowering: no approval, at once; written and sealed in the background).
   *  null = unknown pair. */
  closeAlwaysOpen(peerId: string): PeerRecord | null;
  /** Etap 2: "Hold answers for review" of a pair; off (answers leave at once) needs the approval `always-open`. */
  planHold(a: HumanApproval | null, peerId: string, on: boolean): PeerChange;
  remove(a: HumanApproval, peerId: string): void;
  /** Gives the role `own` (needs a human approval, the pinned key the human saw and the login of this Mac). Checks run
   *  before the returned promise (a refused approval throws at once); `seal` signs the role with the installation key.
   *  The role counts only once it is on disk (the promise rejects with PersistError otherwise). */
  grantOwn(a: HumanApproval, peerId: string, keyId: string, selfLogin: string | null, seal?: OwnSealer): Promise<PeerRecord>;
  /** Drops the role `own` (lowering trust: no approval needed). null = unknown pair. */
  dropOwn(peerId: string): PeerRecord | null;
  /** Writes the pairs now; resolves once they are on disk, PersistError otherwise (memory keeps the change). */
  persist(): Promise<void>;
  /** The protocol a verified request or answer of this pair said (unsigned header; 1 = none) and the lowest one it
   *  still talks to (null = not said). Memory now, written in the background; never a change of trust or of the seal. */
  noteProtocol(peerId: string, protocol: number, min: number | null): void;
}

/** Signs the role of a pair (`own-seal.ts`). */
export type OwnSealer = (p: PeerRecord) => Promise<OwnGrant>;

const newPeerId = (): string => `peer_${randomBytes(8).toString("hex")}`;
export const newInviteId = (): string => randomBytes(16).toString("base64url");

export class FileTrustStore implements TrustStore {
  private peers: PeerRecord[] = [];
  /** Pairs removed here by a person (etap 1), kept next to the pairs in `peers.json` under `removed` (an older build
   *  reads only `peers` and leaves this key out when it writes). */
  private removed: RemovalRecord[] = [];
  /** What `peers.json` holds: the pairs, and the removal records when there are any. */
  private shape(peers: PeerRecord[]): object { return { v: 1, peers, ...(this.removed.length ? { removed: this.removed } : {}) }; }
  private readonly snapshot = (): object => this.shape(this.peers);
  private readonly file: AtomicJsonFile;
  /** Invite links made here (`links.json`, hashes only). */
  private links: LinkRecord[] = [];
  private readonly linksFile: AtomicJsonFile;
  /** Seals of links (set by the core when seals apply); null = the file is trusted as read (tests). */
  linkSealer: LinkSealer | null = null;
  /** Key id a pair joined by a link must answer with. On disk only with a seal of the installation key
   *  (`expectKeyId` + `expectSeal`): a file edit can never make a pair active without the code comparison, and a
   *  restart before the answer arrives keeps the expectation. */
  private readonly expected = new Map<string, string>();
  /** Seals of expectations (set by the core when seals apply); null = the file is trusted as read (tests). */
  expectSealer: ExpectSealer | null = null;
  /** Seals (set by the core when seals apply); null = files are trusted as read (tests built with `"file-ok"`). */
  sealer: PairSealer | null = null;
  /** Pairs (by id; new ones by address) with a durable commit under way. */
  private readonly committing = new Set<string>();
  /** With seals: an approval for an action of `APP_ONLY_ACTIONS` counts only when it was minted for the app process. */
  appOnly = false;
  /** Addresses on local test ports are read from the file (set by the core from its `sandbox`); outside a sandbox such a
   *  record is dropped at read, since no pairing on a real Mac can have made it. */
  sandbox = false;
  constructor(dir: string, private readonly now: () => number = Date.now, onError: (e: unknown) => void = () => undefined) {
    this.file = new AtomicJsonFile(join(dir, FILES.peers), onError);
    this.linksFile = new AtomicJsonFile(join(dir, FILES.links), onError);
  }

  /** `ownValid` (with `keyPolicy: "supervisor-only"`): a role without a valid seal is read as a person (in memory).
   *  With a `sealer`, a pair in a trusted state without a valid pair seal is read as untrusted (shown, never trusted,
   *  waiting for the code comparison; `untrustedBy` says why); one whose seal proves the pair but not its state is read
   *  as paused with questions closed (a changed key keeps waiting, and goes back to paused) and sealed again that way
   *  before `load` resolves (written in the background). Only fields the old seal covered are sealed again: the new
   *  seal changes the state and `alwaysOpenQuestions` only, and only towards less trust. */
  async load(ownValid?: (p: PeerRecord) => boolean): Promise<void> {
    const raw = await readJsonFile(this.file.path, this.now) as { v?: number; peers?: unknown[]; removed?: unknown[] } | null;
    const opts = { sandbox: this.sandbox };
    this.peers = raw && raw.v === 1 && Array.isArray(raw.peers) ? raw.peers.map((v) => sanitizePeerRecord(v, opts)).filter((p): p is PeerRecord => !!p) : [];
    this.removed = raw && raw.v === 1 && Array.isArray(raw.removed) ? raw.removed.map((v) => sanitizeRemoval(v, opts)).filter((r): r is RemovalRecord => !!r) : [];
    this.pruneRemoved();
    if (ownValid) for (const p of this.peers) if (p.role === "own" && !ownValid(p)) { p.role = "person"; delete p.ownGrant; }
    if (this.sealer) {
      const reseal: PeerRecord[] = [];
      for (const p of this.peers) {
        if (!TRUSTED_STATES.has(p.state)) continue;
        const c = this.sealer.check(p);
        if (c === "state") continue;
        if (c === "pair") {
          // The pause gets its reason only when this read made it (a pair already paused by a human keeps none).
          const was = p.state === "key-changed" ? (p.keyChangedFrom ?? "active") : p.state;
          if (was === "active") p.pausedBy = p.pairSeal?.v === 1 ? "update" : "check";
          if (p.state === "key-changed") p.keyChangedFrom = "paused";
          else p.state = "paused";
          p.alwaysOpenQuestions = false;
          reseal.push(p);
          continue;
        }
        // A pair that never had a pair seal (any role) comes from a version before pair seals: nothing of it was
        // sealed, so it is compared again without blame. A pair seal that does not match means a change outside the
        // service.
        p.untrustedBy ??= !p.pairSeal ? "update" : "check";
        p.untrusted = true;
        p.role = "person";
        delete p.ownGrant;
      }
      for (const p of reseal) p.pairSeal = await this.sealer.seal({ ...p });
      if (reseal.length) void this.file.write(this.snapshot);
    }
    this.restoreExpected();
    this.pruneInvites();
    await this.loadLinks();
  }

  /** Expectations of link invites read from disk: kept only on an invite out made by a link whose seal verifies with
   *  the installation key for exactly this pair, invite and key; anything else loses both fields (written back in the
   *  background) and the answer waits for the code comparison. */
  private restoreExpected(): void {
    this.expected.clear();
    let dropped = false;
    for (const p of this.peers) {
      if (p.expectKeyId === undefined && p.expectSeal === undefined && p.repairInviteId === undefined) continue;
      // A repair exchange (etap 1) binds its own invite id; a link invite binds the invite out.
      const repair = p.repairInviteId !== undefined;
      const inviteId = repair ? p.repairInviteId : p.inviteId;
      const subject = inviteId && p.expectKeyId ? { peerId: p.peerId, inviteId, keyId: p.expectKeyId } : null;
      const ok = !!subject && (repair ? !!p.key && (p.state === "active" || p.state === "paused")
        : p.state === "invited-out" && (p.viaLink === true || p.viaTailnet === true) && !p.untrusted)
        && (this.expectSealer ? this.expectSealer.check(subject, p.expectSeal) : true);
      if (ok) { this.expected.set(p.peerId, p.expectKeyId!); continue; }
      // Without a valid seal a repair exchange is not open any more (an accept for it is refused; the next repair
      // starts a fresh one).
      delete p.expectKeyId;
      delete p.expectSeal;
      delete p.repairInviteId;
      delete p.repairSentAt;
      delete p.viaTailnet;
      delete p.tsLogin;
      dropped = true;
    }
    if (dropped) void this.file.write(this.snapshot);
  }
  flush(): Promise<void> { return Promise.all([this.file.flush(), this.linksFile.flush()]).then(() => undefined); }
  /** Writes the pairs now; resolves once they are on disk, PersistError otherwise (memory keeps the change). */
  persist(): Promise<void> {
    return this.file.commit(this.snapshot).catch((e) => { throw new PersistError(persistCause(e)); });
  }
  /** Called after every change of the pairs (live view streams close when a pair is paused, removed or re-keyed). */
  onChange: (() => void) | null = null;
  private save(): void {
    void this.file.write(this.snapshot);
    this.changed();
  }
  private changed(): void { if (this.onChange) { try { this.onChange(); } catch { /* listener */ } } }

  list(): readonly PeerRecord[] { this.pruneInvites(); return this.peers.map((p) => ({ ...p })); }
  byId(peerId: string): PeerRecord | null { return this.peers.find((p) => p.peerId === peerId) ?? null; }
  byLogin(login: string): PeerRecord | null { return this.peers.find((p) => p.login === login) ?? null; }
  byKeyId(keyId: string): PeerRecord | null { return this.peers.find((p) => p.keyId === keyId) ?? null; }
  allByLogin(login: string): PeerRecord[] { return this.peers.filter((p) => p.login === login).map((p) => ({ ...p })); }

  private need(a: HumanApproval, action: ApprovalAction, subject: string): void {
    if (!(a instanceof HumanApproval)) throw new TrustError("no-approval");
    if (this.appOnly && APP_ONLY_ACTIONS.has(action) && !a.fromApp) throw new TrustError("no-approval");
    if (!a.consume(action, subject, this.now())) throw new TrustError("no-approval");
  }
  private get(peerId: string): PeerRecord {
    const p = this.byId(peerId);
    if (!p) throw new TrustError("unknown-peer");
    return p;
  }
  private touch(p: PeerRecord, patch: Partial<PeerRecord>): PeerRecord {
    Object.assign(p, patch, { updatedAt: this.now() });
    this.save();
    this.resealLater(p);
    return { ...p };
  }
  /** With seals: a pair changed in memory without a commit (a lowering) is sealed again with its new state in the
   *  background; until that lands, the file holds the old seal, which reads as paused after a restart. A seal made
   *  for a state the pair has left meanwhile is dropped. */
  private resealLater(p: PeerRecord): void {
    const sealer = this.sealer;
    // Only a pair whose current seal still proves it (its key, login and address) is sealed again with a new state.
    if (!sealer || !TRUSTED_STATES.has(p.state) || p.untrusted || !pairTrustOf(p) || sealer.check(p) !== "pair") return;
    void sealer.seal({ ...p }).then((seal) => {
      if (!this.peers.includes(p) || p.untrusted || sealer.check({ ...p, pairSeal: seal }) !== "state") return;
      p.pairSeal = seal;
      void this.file.write(this.snapshot);
    }, () => undefined);
  }
  private change(p: PeerRecord | null, next: PeerRecord): PeerChange {
    return { rec: p, next: { ...next, updatedAt: this.now() }, ...(p ? { from: p.state } : {}) };
  }
  private guarded(guard: () => void, p: PeerRecord | null, next: PeerRecord): PeerChange {
    return { ...this.change(p, next), guard };
  }

  /** Applies a change in memory now (the write follows in the background). */
  apply(ch: PeerChange): PeerRecord {
    if (ch.rec) {
      if (!this.peers.includes(ch.rec)) throw new TrustError("unknown-peer");
      for (const k of Object.keys(ch.rec)) if (!(k in ch.next)) delete (ch.rec as unknown as Record<string, unknown>)[k];
      Object.assign(ch.rec, ch.next);
    } else this.peers.push(ch.next);
    this.syncExpected(ch.rec ?? ch.next);
    this.save();
    this.resealLater(ch.rec ?? ch.next);
    return { ...(ch.rec ?? ch.next) };
  }

  /** The expectation in memory follows the record: a pair whose record no longer carries one has none. */
  private syncExpected(p: PeerRecord): void {
    if (!p.expectKeyId) this.expected.delete(p.peerId);
  }

  /** Raising trust: the change is sealed (with seals), written, and only then takes effect in this process. A failed
   *  write throws PersistError and leaves memory as it was, so the gate keeps treating the pair as before. One commit
   *  of a pair at a time (another one gets `in-progress` before anything is written); a pair that moved on meanwhile
   *  (paused, re-keyed, removed) is refused once the file holds memory again, so a lowering is never undone. */
  async commit(ch: PeerChange): Promise<PeerRecord> {
    const lock = ch.rec ? ch.rec.peerId : `new:${ch.next.address}`;
    if (this.committing.has(lock)) throw new TrustError("in-progress");
    const moved = () => (ch.rec ? (!this.peers.includes(ch.rec) ? "unknown-peer" : ch.from !== undefined && ch.rec.state !== ch.from ? "bad-state" : null) : null);
    const before = moved();
    if (before) throw new TrustError(before);
    this.committing.add(lock);
    try {
      const next = { ...ch.next };
      if (this.sealer && TRUSTED_STATES.has(next.state) && !next.untrusted) next.pairSeal = await this.sealer.seal(next);
      const sealed = moved();
      if (sealed) throw new TrustError(sealed);
      // Memory takes the change inside the write queue (right after the file is on disk, before the next snapshot of
      // peers.json), so a durable change of another pair written next never drops this one.
      let after: "unknown-peer" | "bad-state" | null = null;
      await this.file.commit(() => {
        const m = moved();
        if (m) throw new TrustError(m);
        ch.guard?.();
        return this.shape(ch.rec ? this.peers.map((o) => (o === ch.rec ? next : o)) : [...this.peers, next]);
      }, () => {
        after = moved();
        if (after) return;
        if (ch.rec) {
          for (const k of Object.keys(ch.rec)) if (!(k in next)) delete (ch.rec as unknown as Record<string, unknown>)[k];
          Object.assign(ch.rec, next);
        } else this.peers.push(next);
        this.syncExpected(ch.rec ?? next);
      }).catch((e) => { throw e instanceof TrustError ? e : new PersistError(persistCause(e)); });
      if (after) {
        await this.persist().catch(() => undefined);
        throw new TrustError(after);
      }
      this.changed();
      return { ...(ch.rec ?? next) };
    } finally { this.committing.delete(lock); }
  }

  /** An incoming invite older than INVITE_TTL_MS is dropped (the 20 waiting invites, at most 2 of one login, cannot be
   *  held forever). */
  private pruneInvites(): void {
    const cut = this.now() - INVITE_TTL_MS;
    const keep = this.peers.filter((p) => !(p.state === "invited-in" && p.createdAt < cut));
    if (keep.length !== this.peers.length) { this.peers = keep; this.save(); }
  }

  planIncomingInvite(input: { login: string; displayName: string; address: string; key: JwkP256; inviteId: string; version?: string | null; viaLink?: boolean }): PeerChange {
    // Identity of a pair is its key: a second Mac of a known login is a new pair (same key or same address = duplicate).
    this.pruneInvites();
    const keyId = jwkThumbprint(input.key);
    const guard = () => {
      if (this.peers.some((p) => p.keyId === keyId || p.candidateKeyId === keyId || (p.login === input.login && p.address === input.address))) throw new TrustError("duplicate");
      const waiting = this.peers.filter((p) => p.state === "invited-in");
      if (waiting.length >= PENDING_INVITES_MAX || waiting.filter((p) => p.login === input.login).length >= PENDING_INVITES_PER_LOGIN_MAX) throw new TrustError("too-many");
    };
    guard();
    const t = this.now();
    return this.guarded(guard, null, { peerId: newPeerId(), login: input.login, displayName: input.displayName, address: input.address,
      key: input.key, keyId, state: "invited-in", alwaysOpenQuestions: false, inviteId: input.inviteId,
      createdAt: t, updatedAt: t, createdVia: "invite", ...(input.version ? { peerVersion: input.version } : {}), ...(input.viaLink ? { viaLink: true } : {}) });
  }
  recordIncomingInvite(input: { login: string; displayName: string; address: string; key: JwkP256; inviteId: string; version?: string | null; viaLink?: boolean }): PeerRecord {
    return this.apply(this.planIncomingInvite(input));
  }

  markKeyChanged(peerId: string, candidate: JwkP256, inviteId?: string): PeerRecord | null {
    const p = this.byId(peerId);
    if (!p || !TRUSTED_STATES.has(p.state) || p.untrusted) return null;
    // A waiting candidate is never replaced by another key: the human may be comparing its words right now, and a
    // confirmation must pin exactly the key whose words were shown. It goes only by a confirmation, a request signed
    // with the pinned key (`dropKeyCandidate`) or removing the pair.
    const keyId = jwkThumbprint(candidate);
    if (p.state === "key-changed" && p.candidateKeyId && p.candidateKeyId !== keyId) return null;
    const from = p.state === "key-changed" ? (p.keyChangedFrom ?? "active") : p.state === "paused" ? "paused" : "active";
    // Etap 5: the invite of a Mac set up again (it invited this one with its new key) is answered once a person here
    // confirms the key; the latest invite of the same candidate wins (its earlier ones may have expired there).
    const invite = inviteId ?? (p.state === "key-changed" && p.candidateKeyId === keyId ? p.candidateInviteId : undefined);
    if (invite === undefined) delete p.candidateInviteId;
    return this.touch(p, { state: "key-changed", candidateKey: candidate, candidateKeyId: keyId, keyChangedFrom: from, role: "person", ownGrant: null,
      ...(invite !== undefined ? { candidateInviteId: invite } : {}) });
  }

  async dropKeyCandidate(peerId: string): Promise<PeerRecord | null> {
    const p = this.byId(peerId);
    if (!p || p.state !== "key-changed") return null;
    // Restoring the state is raising: in effect only once it is on disk (PersistError otherwise, still key-changed).
    const { candidateInviteId: _ci, ...rest } = p;
    return this.commit({ rec: p, from: p.state,
      next: { ...rest, state: p.keyChangedFrom ?? "active", candidateKey: null, candidateKeyId: null, keyChangedFrom: null, updatedAt: this.now() } });
  }

  planInvite(a: HumanApproval, input: { displayName: string; address: string }): PeerChange {
    this.need(a, "invite", input.address);
    if (this.peers.some((p) => p.address === input.address)) throw new TrustError("duplicate");
    const t = this.now();
    return this.change(null, { peerId: newPeerId(), login: null, displayName: input.displayName, address: input.address, key: null, keyId: null,
      state: "invited-out", alwaysOpenQuestions: false, inviteId: newInviteId(), createdAt: t, updatedAt: t, createdVia: "human" });
  }
  invite(a: HumanApproval, input: { displayName: string; address: string }): PeerRecord { return this.apply(this.planInvite(a, input)); }

  planAccept(a: HumanApproval, peerId: string, keyId: string): PeerChange {
    this.need(a, "accept", peerId);
    const p = this.get(peerId);
    if (p.state !== "invited-in") throw new TrustError("bad-state");
    if (p.keyId !== keyId) throw new TrustError("key-mismatch");
    return this.change(p, { ...p, state: "active", createdVia: "human" });
  }
  accept(a: HumanApproval, peerId: string, keyId: string): PeerRecord { return this.apply(this.planAccept(a, peerId, keyId)); }

  /** Etap 5: the pair request that spent a link made for exactly this account (the link's seal binds it): accepted
   *  without a second click. The human gesture was making the link for that person (`invite-link` on `link:<login>`),
   *  so this is the only accept without a `HumanApproval`, and only for an invite in made by such a link. */
  planAcceptByLink(peerId: string, forLogin: string): PeerChange {
    const p = this.get(peerId);
    if (p.state !== "invited-in" || p.viaLink !== true || p.untrusted || !sameLogin(p.login, forLogin)) throw new TrustError("bad-state");
    return this.change(p, { ...p, state: "active", createdVia: "human" });
  }

  /** The answer to our invite waits as `unconfirmed` until the human here compares its code (`planConfirmPair`).
   *  With seals (the real service) this holds for every login, this Mac's own included: the login is a header that a
   *  local process can forge, so it never stands in for the code comparison. Only stores without seals (tests built
   *  with `"file-ok"`) still make another Mac of this login (`selfLogin`) active at once. */
  planCompleteOutgoing(peerId: string, login: string, key: JwkP256, inviteId: string, opts: { selfLogin?: string | null; version?: string | null } = {}): PeerChange {
    const p = this.get(peerId);
    if (p.state !== "invited-out" || p.createdVia !== "human" || !p.inviteId || p.inviteId !== inviteId) throw new TrustError("bad-state");
    const keyId = jwkThumbprint(key);
    const guard = () => {
      if (this.peers.some((o) => o !== p && (o.keyId === keyId || (o.login === login && o.address === p.address)))) throw new TrustError("duplicate");
    };
    guard();
    const same = !this.sealer && !this.appOnly && !!opts.selfLogin && login === opts.selfLogin;
    // Joined by a link: the key the link named is the key the person who sent it holds. Only that exact key makes the
    // pair active without the code comparison; any other key waits for it and the record says the key did not match.
    // Etap 5: an invite from the list of the same network carries the key proven at that address and the account the
    // app confirmed: only that key from that login is active at once; anything else is an ordinary answer (the code).
    const tailnet = p.viaTailnet === true;
    const expect = p.viaLink === true || tailnet ? this.expected.get(p.peerId) : undefined;
    const linked = expect !== undefined && expect === keyId && (!tailnet || sameLogin(p.tsLogin, login));
    // The invite is answered: its expectation (on disk and in memory) ends with it.
    const { owedInviteUntil: _owed, expectKeyId: _ek, expectSeal: _es, viaTailnet: _vt, tsLogin: _tl, ...rest } = p;
    return this.guarded(guard, p, { ...rest, state: same || linked ? "active" : "unconfirmed", login, key, keyId, inviteId: null,
      ...(opts.version ? { peerVersion: opts.version } : {}), ...(expect !== undefined && !linked && !tailnet ? { linkKeyMismatch: true } : {}) });
  }
  completeOutgoing(peerId: string, login: string, key: JwkP256, inviteId: string, opts: { selfLogin?: string | null; version?: string | null } = {}): PeerRecord {
    return this.apply(this.planCompleteOutgoing(peerId, login, key, inviteId, opts));
  }

  /** The human on this Mac compared the code of a pair waiting for it (`unconfirmed`, or a record read without a seal). */
  planConfirmPair(a: HumanApproval, peerId: string, keyId: string): PeerChange {
    this.need(a, "confirm-pair", peerId);
    const p = this.get(peerId);
    if (p.state !== "unconfirmed" && !p.untrusted) throw new TrustError("bad-state");
    if (!p.key || p.keyId !== keyId) throw new TrustError("key-mismatch");
    const { untrusted: _u, untrustedBy: _why, linkKeyMismatch: _lm, ...rest } = p;
    return this.change(p, { ...rest, state: p.state === "unconfirmed" ? "active" : p.state, createdVia: "human" });
  }

  planConfirmKey(a: HumanApproval, peerId: string, keyId: string): PeerChange {
    this.need(a, "confirm-key", peerId);
    const p = this.get(peerId);
    if (p.state !== "key-changed" || !p.candidateKey || p.candidateKeyId !== keyId || p.untrusted) throw new TrustError("key-mismatch");
    // A confirmed new key is a new device as far as the role is concerned: `own` must be given again.
    // Etap 5: the invite that offered the key (a Mac set up again invited this one) becomes the pair's invite, so the
    // core answers it with `pair/accept` and the other Mac stops waiting.
    const { candidateInviteId: invite, ...rest } = p;
    return this.change(p, { ...rest, state: p.keyChangedFrom ?? "active", key: p.candidateKey, keyId: p.candidateKeyId, candidateKey: null, candidateKeyId: null,
      keyChangedFrom: null, role: "person", ownGrant: null, ...(invite ? { inviteId: invite } : {}) });
  }
  confirmKey(a: HumanApproval, peerId: string, keyId: string): PeerRecord { return this.apply(this.planConfirmKey(a, peerId, keyId)); }

  planSetState(a: HumanApproval, peerId: string, s: "paused" | "active"): PeerChange {
    this.need(a, s === "paused" ? "pause" : "resume", peerId);
    const p = this.get(peerId);
    const from: PeerState[] = s === "paused" ? ["active"] : ["paused"];
    if (!from.includes(p.state) || (s === "active" && p.untrusted)) throw new TrustError("bad-state");
    const { pausedBy: _why, ...rest } = p;
    return this.change(p, { ...rest, state: s });
  }
  setState(a: HumanApproval, peerId: string, s: "paused" | "active"): PeerRecord { return this.apply(this.planSetState(a, peerId, s)); }

  /** Questions of a pair open straight for an answer (on: raising, committed before it counts; off: lowering). */
  planAlwaysOpen(a: HumanApproval, peerId: string, on: boolean): PeerChange {
    this.need(a, "always-open", peerId);
    const p = this.get(peerId);
    return this.change(p, { ...p, alwaysOpenQuestions: on });
  }
  setAlwaysOpen(a: HumanApproval, peerId: string, on: boolean): PeerRecord { return this.apply(this.planAlwaysOpen(a, peerId, on)); }

  closeAlwaysOpen(peerId: string): PeerRecord | null {
    const p = this.byId(peerId);
    if (!p) return null;
    if (!p.alwaysOpenQuestions) return { ...p };
    return this.touch(p, { alwaysOpenQuestions: false });
  }

  /** On (the agent's answers wait for the person here) lowers and needs nothing; off raises and needs the approval. */
  planHold(a: HumanApproval | null, peerId: string, on: boolean): PeerChange {
    if (!on) {
      if (!a) throw new TrustError("no-approval");
      this.need(a, "always-open", peerId);
    }
    const p = this.get(peerId);
    const { holdAnswers: _h, ...rest } = p;
    return this.change(p, on ? { ...rest, holdAnswers: true } : rest);
  }

  /** A pairing message owed to the other Mac (null clears it); written in the background, retried after a restart. */
  setOwed(peerId: string, patch: { owedAcceptUntil?: number | null; owedInviteUntil?: number | null }): void {
    const p = this.byId(peerId);
    if (!p) return;
    for (const [k, v] of Object.entries(patch)) {
      if (v === null || v === undefined) delete (p as unknown as Record<string, unknown>)[k];
      else (p as unknown as Record<string, unknown>)[k] = v;
    }
    void this.file.write(this.snapshot);
  }

  /** Protocol said by the other Mac (a hint, outside the pair seal): memory now, written in the background like `setOwed`;
   *  `updatedAt` and the change listeners stay untouched (nothing about trust changed). */
  noteProtocol(peerId: string, protocol: number, min: number | null): void {
    const p = this.byId(peerId);
    if (!p) return;
    const minNow = min !== null && min <= protocol ? min : undefined;
    if (p.peerProtocol === protocol && p.peerProtocolMin === minNow) return;
    p.peerProtocol = protocol;
    if (minNow === undefined) delete p.peerProtocolMin;
    else p.peerProtocolMin = minNow;
    void this.file.write(this.snapshot);
  }

  grantOwn(a: HumanApproval, peerId: string, keyId: string, selfLogin: string | null, seal?: OwnSealer): Promise<PeerRecord> {
    this.need(a, "own", peerId);
    const p = this.get(peerId);
    const check = () => {
      if (p.state !== "active" || !p.key || !p.login || p.untrusted) throw new TrustError("bad-state");
      if (!selfLogin || p.login !== selfLogin) throw new TrustError("not-own-login");
      if (p.keyId !== keyId) throw new TrustError("key-mismatch");
    };
    check();
    const from = p.state;
    return (async () => {
      const grant = seal ? await seal({ ...p }) : null;
      // The pair may have changed (removed, re-keyed) while the seal was made.
      if (!this.peers.includes(p)) throw new TrustError("unknown-peer");
      check();
      // Raising: in effect only once it is on disk (PersistError otherwise, the pair stays a person).
      return this.commit({ rec: p, next: { ...p, role: "own", ownGrant: grant, updatedAt: this.now() }, from });
    })();
  }

  dropOwn(peerId: string): PeerRecord | null {
    const p = this.byId(peerId);
    if (!p) return null;
    if (p.role !== "own") return { ...p };
    return this.touch(p, { role: "person", ownGrant: null });
  }

  /** A person's Remove of a pair that had a key (not a decline, not an invite cancelled or answered) leaves a removal
   *  record: an automatic repair from that key is refused with `removed` (a person's invite still shows a card). */
  remove(a: HumanApproval, peerId: string): void {
    const p = this.get(peerId);
    this.need(a, p.state === "invited-in" ? (a?.action === "decline" ? "decline" : "remove") : "remove", peerId);
    this.peers = this.peers.filter((o) => o !== p);
    this.expected.delete(peerId);
    if (p.key && p.keyId && p.login && p.state !== "invited-in" && p.state !== "invited-out") {
      this.removed = this.removed.filter((r) => !(r.login === p.login && r.keyId === p.keyId));
      this.removed.push({ login: p.login, keyId: p.keyId, address: p.address, at: this.now() });
      this.pruneRemoved();
    }
    this.save();
  }

  // ── removal records (etap 1) ──

  /** Kept REMOVED_KEEP_MS and at most REMOVED_MAX (the newest stay). */
  private pruneRemoved(): void {
    const cut = this.now() - REMOVED_KEEP_MS;
    this.removed = this.removed.filter((r) => r.at >= cut).slice(-REMOVED_MAX);
  }
  /** Removal records (copies), oldest first. */
  removals(): RemovalRecord[] { this.pruneRemoved(); return this.removed.map((r) => ({ ...r })); }
  /** A person here removed the pair of this login and key. */
  removedFor(login: string, keyId: string): boolean {
    this.pruneRemoved();
    return this.removed.some((r) => r.login === login && r.keyId === keyId);
  }
  /** The person here invites, accepts or reconnects that key (or that address) again: its removal record goes, with
   *  any notice still owed to it. Written in the background. */
  forgetRemoval(m: { login?: string | null; keyId?: string | null; address?: string | null }): void {
    const before = this.removed.length;
    this.removed = this.removed.filter((r) => !((m.address && r.address === m.address) || (m.login && m.keyId && r.login === m.login && r.keyId === m.keyId)));
    if (this.removed.length !== before) void this.file.write(this.snapshot);
  }
  /** The disconnect notice to the Mac of a removal record is still owed until `until` (null = no longer owed). */
  setByeOwed(keyId: string, login: string, until: number | null, key?: JwkP256 | null): void {
    const r = this.removed.find((x) => x.keyId === keyId && x.login === login);
    if (!r) return;
    if (until === null) { delete r.byeOwedUntil; delete r.key; } else if (key) { r.byeOwedUntil = until; r.key = key; }
    void this.file.write(this.snapshot);
  }

  // ── pair lifecycle (etap 1) ──

  /** The other Mac said it removed the pair, or refused its repair with `removed` (lowering, no approval): `gone` is
   *  set and an open repair exchange ends. In effect at once; written in the background (`persist` to wait). */
  markGone(peerId: string): PeerRecord | null {
    const p = this.byId(peerId);
    if (!p) return null;
    for (const k of ["repairInviteId", "repairSentAt", "expectKeyId", "expectSeal"] as const) delete p[k];
    this.expected.delete(peerId);
    return this.touch(p, { gone: { by: "peer", at: this.now() } });
  }

  /** A `pair` request without the repair header, signed by the pinned key of a pair the other Mac said it removed
   *  (`gone`): its person invited this Mac again. Nothing about the key, the state or the trust here changes (a person
   *  here approved that key and never removed it; the inviting side still compares the code of our answer). `gone`
   *  and any open repair exchange go, the invite id becomes theirs and our answer (`pair/accept`) is owed until
   *  `owedUntil`. On disk before the answer (PersistError otherwise). null = no such pair any more. */
  async rejoin(peerId: string, inviteId: string, owedUntil: number): Promise<PeerRecord | null> {
    const p = this.byId(peerId);
    if (!p || !p.gone || !p.key || p.untrusted || (p.state !== "active" && p.state !== "paused")) return null;
    const { gone: _g, repairInviteId: _r, repairSentAt: _s, expectKeyId: _k, expectSeal: _e, ...rest } = p;
    const done = await this.commit({ rec: p, from: p.state, next: { ...rest, inviteId, owedAcceptUntil: owedUntil, updatedAt: this.now() } });
    this.expected.delete(peerId);
    return done;
  }

  /** A repair exchange on a pair that keeps its key: a fresh invite id (Reconnect, a pasted link, or none open yet)
   *  and the key the answer must carry (the pinned one; a pasted link names its own), sealed with the installation key
   *  (`mp.expect.v1` over {peerId, repairInviteId, keyId}). `approval` (Reconnect: `reconnect` on the pair; a link:
   *  `invite` on its address) is consumed before anything else; a Reconnect also clears `gone`. Nothing about the key,
   *  the state or the trust of the pair changes; a pair read without its seal stays untrusted. */
  async planRepair(peerId: string, opts: { approval?: { a: HumanApproval; action: "reconnect" | "invite"; subject: string }; expectKeyId?: string; fresh?: boolean } = {}): Promise<PeerChange> {
    if (opts.approval) this.need(opts.approval.a, opts.approval.action, opts.approval.subject);
    const p = this.get(peerId);
    if (!p.key || !p.keyId || !p.login || (p.state !== "active" && p.state !== "paused")) throw new TrustError("bad-state");
    const from = p.state;
    const inviteId = !opts.fresh && !opts.approval && p.repairInviteId && !this.repairExpired(p) ? p.repairInviteId : newInviteId();
    const keyId = opts.expectKeyId ?? p.keyId;
    const seal = this.expectSealer ? await this.expectSealer.seal({ peerId, inviteId, keyId }) : null;
    const { expectSeal: _old, repairSentAt: sent, ...rest } = p;
    // A retry of the same exchange keeps "the other person sees a card"; a fresh invite id starts over.
    const keepSent = inviteId === p.repairInviteId && sent !== undefined && !this.repairExpired(p) ? { repairSentAt: sent } : {};
    const next: PeerRecord = { ...rest, repairInviteId: inviteId, expectKeyId: keyId, ...(seal ? { expectSeal: seal } : {}), ...keepSent, updatedAt: this.now() };
    if (opts.approval) delete next.gone;
    return { rec: p, from, next };
  }
  /** Commits a repair exchange; its expected key counts once it is on disk. */
  async commitRepair(ch: PeerChange): Promise<PeerRecord> {
    const p = await this.commit(ch);
    if (p.repairInviteId && p.expectKeyId && this.byId(p.peerId)?.repairInviteId === p.repairInviteId) this.expected.set(p.peerId, p.expectKeyId);
    return p;
  }
  /** The open repair exchange whose invite id this answer echoes, signed by `keyId` from that login and address:
   *  `same` = the pinned key, which is also the key expected (the repair completes); `new-key` = the key a pasted
   *  link named, other than the pinned one (today's key change: the person compares the code). null = no such
   *  exchange, or another key (refused, nothing changes). */
  repairOf(invite: string, keyId: string, login: string, address: string): { peer: PeerRecord; match: "same" | "new-key" } | null {
    const p = this.peers.find((o) => o.repairInviteId === invite);
    if (p && this.repairExpired(p)) {
      // Past its window nobody answers that exchange any more (lowering: it ends here, a later repair starts afresh).
      for (const k of ["repairInviteId", "repairSentAt", "expectKeyId", "expectSeal"] as const) delete p[k];
      this.expected.delete(p.peerId);
      this.save();
      return null;
    }
    if (!p || !p.key || p.login !== login || p.address !== address) return null;
    const expect = this.expected.get(p.peerId);
    if (!expect) return null;
    // Etap 5: a key a person here confirmed meanwhile (the other Mac was set up again; Reconnect proved its new key at
    // that address and a person clicked "Trust new key") is the pinned key now: its answer completes the same exchange.
    if (p.keyId === keyId && expect !== keyId && TRUSTED_STATES.has(p.state) && p.state !== "key-changed") return { peer: { ...p }, match: "same" };
    if (expect !== keyId) return null;
    if (p.keyId === keyId) return { peer: { ...p }, match: "same" };
    return p.untrusted || !TRUSTED_STATES.has(p.state) ? null : { peer: { ...p }, match: "new-key" };
  }
  /** A repair exchange whose request reached the other Mac more than OUTBOX_TTL_MS ago is no longer answered. */
  private repairExpired(p: PeerRecord): boolean {
    return typeof p.repairSentAt === "number" && p.repairSentAt <= this.now() - OUTBOX_TTL_MS;
  }

  /** The other Mac answered a repair with the pinned key: the exchange ends and `gone` goes. No key, state or trust
   *  changes (an untrusted pair stays untrusted). Resolves once it is on disk (PersistError otherwise). */
  async finishRepair(peerId: string): Promise<PeerRecord | null> {
    const p = this.byId(peerId);
    if (!p) return null;
    for (const k of ["repairInviteId", "repairSentAt", "expectKeyId", "expectSeal", "gone"] as const) delete p[k];
    this.expected.delete(peerId);
    p.updatedAt = this.now();
    this.changed();
    await this.persist();
    return { ...p };
  }
  /** The repair request reached the other Mac and waits for its person (display only). */
  noteRepairSent(peerId: string, at: number | null): void {
    const p = this.byId(peerId);
    if (!p || !p.repairInviteId) return;
    // The first delivery of this exchange counts (its window is not stretched by retries of the same invite id).
    if (at === null) delete p.repairSentAt; else if (typeof p.repairSentAt !== "number") p.repairSentAt = at;
    void this.file.write(this.snapshot);
  }

  // ── invite links ──

  /** Joined by a link: the key id the answer must carry for the pair to become active without the code comparison.
   *  Sealed (with seals) and written with the record through `commit`: it counts only once it is on disk (PersistError
   *  otherwise, and the answer waits for the code comparison). Only an invite out made by a link carries one. */
  async expectKey(peerId: string, keyId: string): Promise<void> {
    const p = this.get(peerId);
    if (p.state !== "invited-out" || (p.viaLink !== true && p.viaTailnet !== true) || !p.inviteId) throw new TrustError("bad-state");
    const subject = { peerId, inviteId: p.inviteId, keyId };
    const seal = this.expectSealer ? await this.expectSealer.seal(subject) : null;
    const { expectSeal: _old, ...rest } = p;
    await this.commit({ rec: p, from: p.state, next: { ...rest, expectKeyId: keyId, ...(seal ? { expectSeal: seal } : {}), updatedAt: this.now() } });
    // The invite may have been answered or dropped while the seal was made (`commit` refuses a pair that moved on).
    if (this.byId(peerId)?.expectKeyId === keyId) this.expected.set(peerId, keyId);
  }
  expectedKey(peerId: string): string | null { return this.expected.get(peerId) ?? null; }

  /** An outgoing invite of a link that could not be delivered is dropped again (lowering; no approval). */
  async dropInvitedOut(peerId: string): Promise<void> {
    const p = this.byId(peerId);
    this.expected.delete(peerId);
    if (!p || p.state !== "invited-out") return;
    this.peers = this.peers.filter((o) => o !== p);
    this.changed();
    await this.persist();
  }

  private async loadLinks(): Promise<void> {
    const raw = await readJsonFile(this.linksFile.path, this.now) as { v?: number; links?: unknown[] } | null;
    const all = raw && raw.v === 1 && Array.isArray(raw.links) ? raw.links.map(sanitizeLink).filter((l): l is LinkRecord => !!l) : [];
    const sealer = this.linkSealer;
    this.links = sealer ? all.filter((l) => sealer.check(l)) : all;
    this.pruneLinks();
  }
  private linksSnapshot = () => ({ v: 1, links: this.links });
  private persistLinks(): Promise<void> {
    return this.linksFile.commit(this.linksSnapshot).catch((e) => { throw new PersistError(persistCause(e)); });
  }
  private pruneLinks(): void {
    const t = this.now();
    this.links = this.links.filter((l) => l.expiresAt + LINK_KEEP_MS > t);
  }
  private isOpen(l: LinkRecord, t: number): boolean { return l.usedAt === null && t < l.expiresAt; }

  /** Links that still work (never their secrets: only when each was made and when it expires). */
  openLinks(): { id: string; createdAt: number; expiresAt: number }[] {
    const t = this.now();
    return this.links.filter((l) => this.isOpen(l, t)).map((l) => ({ id: l.id, createdAt: l.createdAt, expiresAt: l.expiresAt }));
  }

  /** A new one-time link (needs a human approval `invite-link`; with seals only from the app). The secret is returned
   *  once and never kept: only its sha256 goes to disk, which happens before this resolves (PersistError otherwise,
   *  and the link does not exist). Past LINKS_OPEN_MAX open links the oldest open one stops working. */
  async createLink(a: HumanApproval, forLogin: string | null = null): Promise<{ secret: string; expiresAt: number }> {
    // Etap 5: a link for one account is approved for that account (`link:<login>`), a link for anyone as before.
    this.need(a, "invite-link", forLogin ? `link:${forLogin}` : "link");
    this.pruneLinks();
    const t = this.now();
    const secret = randomBytes(LINK_SECRET_BYTES).toString("base64url");
    const rec: LinkRecord = { id: `lnk_${randomBytes(8).toString("hex")}`, hash: sha256(secret).toString("hex"), createdAt: t, expiresAt: t + LINK_TTL_MS, usedAt: null, usedBy: null,
      ...(forLogin ? { forLogin } : {}) };
    if (this.linkSealer) rec.seal = await this.linkSealer.seal(rec);
    const open = this.links.filter((l) => this.isOpen(l, t)).sort((x, y) => x.createdAt - y.createdAt);
    const drop = new Set(open.slice(0, Math.max(0, open.length - (LINKS_OPEN_MAX - 1))).map((l) => l.id));
    const before = this.links;
    this.links = [...this.links.filter((l) => !drop.has(l.id)), rec];
    try { await this.persistLinks(); } catch (e) {
      // The new link does not exist; the dropped ones stay dropped (lowering holds).
      this.links = before.filter((l) => !drop.has(l.id));
      throw e;
    }
    return { secret, expiresAt: rec.expiresAt };
  }

  /** Every open link stops working (lowering: in effect at once; resolves once it is on disk). Returns how many. */
  async revokeLinks(a: HumanApproval): Promise<number> {
    this.need(a, "revoke-links", "link");
    const t = this.now();
    const n = this.links.filter((l) => this.isOpen(l, t)).length;
    this.links = this.links.filter((l) => !this.isOpen(l, t));
    await this.persistLinks();
    return n;
  }

  /** The same lowering without an approval, for the service itself (Multiplayer switched off): every open link stops
   *  at once, in memory first; resolves once it is on disk. Returns how many. */
  async dropOpenLinks(): Promise<number> {
    const t = this.now();
    const n = this.links.filter((l) => this.isOpen(l, t)).length;
    if (!n) return 0;
    this.links = this.links.filter((l) => !this.isOpen(l, t));
    await this.persistLinks();
    return n;
  }

  /** The entrance got a pair request carrying a link secret, signed by `keyId`. The secret is compared by its hash
   *  with every link, in constant time and without stopping at a match. A link that works is spent at once and the
   *  spending is on disk before this resolves (PersistError otherwise; the link stays spent in memory), whatever the
   *  rest of the request does. The same key presenting the same link again (a retry) is `again`, not a second use. */
  async useLink(secret: string, keyId: string): Promise<LinkUse> {
    return (await this.useLinkFor(secret, keyId)).use;
  }

  /** `useLink` with the account the link was made for (etap 5; null = for anyone). */
  async useLinkFor(secret: string, keyId: string): Promise<{ use: LinkUse; forLogin: string | null }> {
    const h = sha256(secret);
    const t = this.now();
    let hit: LinkRecord | null = null;
    for (const l of this.links) {
      const eq = timingSafeEqual(Buffer.from(l.hash, "hex"), h);
      if (eq && !hit) hit = l;
    }
    if (!hit) return { use: "invalid", forLogin: null };
    const forLogin = hit.forLogin ?? null;
    if (hit.usedAt !== null) return { use: hit.usedBy === keyId ? "again" : "used", forLogin };
    if (t >= hit.expiresAt) return { use: "expired", forLogin };
    hit.usedAt = t;
    hit.usedBy = keyId;
    await this.persistLinks();
    return { use: "ok", forLogin };
  }
}

export { sanitizeJwkP256 };
