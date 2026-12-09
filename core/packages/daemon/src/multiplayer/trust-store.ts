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
} from "./constants";
import { AtomicJsonFile, PersistError, persistCause, readJsonFile } from "./fsx";
import { jwkThumbprint } from "./signature";
import type { OwnGrant, PairSeal } from "./own-seal";
import { pairTrustOf } from "./own-seal";
import type { PeerRecord, PeerState } from "./types";
import { sanitizePeerRecord } from "./schema";

export type ApprovalAction = "invite" | "accept" | "decline" | "confirm-key" | "remove" | "pause" | "resume" | "always-open" | "settings"
  /** Stage 1c: give a pair the role `own` on this Mac / send one prompt to another Mac of ours. */
  | "own" | "own-send"
  /** The inviting side compares the code of the person who accepted; turning `acceptRequests` on. */
  | "confirm-pair" | "accept-requests"
  /** A one-time invite link (raising: whoever holds it may ask to pair); dropping open links (lowering). */
  | "invite-link" | "revoke-links";

/** Actions that raise trust: with seals (the real service) only the app process may approve them. Lowering actions
 *  (pause, remove, decline, turning switches off) stay open to any human caller. */
export const APP_ONLY_ACTIONS: ReadonlySet<ApprovalAction> = new Set<ApprovalAction>(
  ["invite", "accept", "confirm-pair", "confirm-key", "resume", "own", "accept-requests", "invite-link"]);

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

/** States in which a pair carries trust (and, with seals, needs a valid pair seal). */
export const TRUSTED_STATES: ReadonlySet<PeerState> = new Set<PeerState>(["active", "paused", "key-changed"]);

/** An invite link as kept on disk: never the secret, only its sha256. `usedBy` = key id of the pair request that
 *  spent it (a retry of that same request is not a second use). */
export interface LinkRecord { id: string; hash: string; createdAt: number; expiresAt: number; usedAt: number | null; usedBy: string | null; seal?: string }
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
  return { id: o.id, hash: o.hash, createdAt: o.createdAt, expiresAt: o.expiresAt, usedAt: o.usedAt as number | null, usedBy,
    ...(typeof o.seal === "string" ? { seal: o.seal } : {}) };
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
  markKeyChanged(peerId: string, candidate: JwkP256): PeerRecord | null;
  /** A request verified with the pinned key arrived while a candidate waits: drop the candidate, restore the state
   *  (on disk before it counts; PersistError otherwise). */
  dropKeyCandidate(peerId: string): Promise<PeerRecord | null>;
  invite(a: HumanApproval, input: { displayName: string; address: string }): PeerRecord;
  accept(a: HumanApproval, peerId: string, keyId: string): PeerRecord;
  completeOutgoing(peerId: string, login: string, key: JwkP256, inviteId: string, opts?: { selfLogin?: string | null; version?: string | null }): PeerRecord;
  confirmKey(a: HumanApproval, peerId: string, keyId: string): PeerRecord;
  setState(a: HumanApproval, peerId: string, s: "paused" | "active"): PeerRecord;
  setAlwaysOpen(a: HumanApproval, peerId: string, on: boolean): PeerRecord;
  remove(a: HumanApproval, peerId: string): void;
  /** Gives the role `own` (needs a human approval, the pinned key the human saw and the login of this Mac). Checks run
   *  before the returned promise (a refused approval throws at once); `seal` signs the role with the installation key.
   *  The role counts only once it is on disk (the promise rejects with PersistError otherwise). */
  grantOwn(a: HumanApproval, peerId: string, keyId: string, selfLogin: string | null, seal?: OwnSealer): Promise<PeerRecord>;
  /** Drops the role `own` (lowering trust: no approval needed). null = unknown pair. */
  dropOwn(peerId: string): PeerRecord | null;
  /** Writes the pairs now; resolves once they are on disk, PersistError otherwise (memory keeps the change). */
  persist(): Promise<void>;
}

/** Signs the role of a pair (`own-seal.ts`). */
export type OwnSealer = (p: PeerRecord) => Promise<OwnGrant>;

const newPeerId = (): string => `peer_${randomBytes(8).toString("hex")}`;
export const newInviteId = (): string => randomBytes(16).toString("base64url");

export class FileTrustStore implements TrustStore {
  private peers: PeerRecord[] = [];
  private readonly file: AtomicJsonFile;
  /** Invite links made here (`links.json`, hashes only). */
  private links: LinkRecord[] = [];
  private readonly linksFile: AtomicJsonFile;
  /** Seals of links (set by the core when seals apply); null = the file is trusted as read (tests). */
  linkSealer: LinkSealer | null = null;
  /** Key id a pair joined by a link must answer with (memory only, never on disk: a file edit can never make a pair
   *  active without the code comparison; after a restart the pair waits for the comparison as any other). */
  private readonly expected = new Map<string, string>();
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
    const raw = await readJsonFile(this.file.path, this.now) as { v?: number; peers?: unknown[] } | null;
    const opts = { sandbox: this.sandbox };
    this.peers = raw && raw.v === 1 && Array.isArray(raw.peers) ? raw.peers.map((v) => sanitizePeerRecord(v, opts)).filter((p): p is PeerRecord => !!p) : [];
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
      if (reseal.length) void this.file.write(() => ({ v: 1, peers: this.peers }));
    }
    this.pruneInvites();
    await this.loadLinks();
  }
  flush(): Promise<void> { return Promise.all([this.file.flush(), this.linksFile.flush()]).then(() => undefined); }
  /** Writes the pairs now; resolves once they are on disk, PersistError otherwise (memory keeps the change). */
  persist(): Promise<void> {
    return this.file.commit(() => ({ v: 1, peers: this.peers })).catch((e) => { throw new PersistError(persistCause(e)); });
  }
  /** Called after every change of the pairs (live view streams close when a pair is paused, removed or re-keyed). */
  onChange: (() => void) | null = null;
  private save(): void {
    void this.file.write(() => ({ v: 1, peers: this.peers }));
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
      void this.file.write(() => ({ v: 1, peers: this.peers }));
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
    this.save();
    this.resealLater(ch.rec ?? ch.next);
    return { ...(ch.rec ?? ch.next) };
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
        return { v: 1, peers: ch.rec ? this.peers.map((o) => (o === ch.rec ? next : o)) : [...this.peers, next] };
      }, () => {
        after = moved();
        if (after) return;
        if (ch.rec) {
          for (const k of Object.keys(ch.rec)) if (!(k in next)) delete (ch.rec as unknown as Record<string, unknown>)[k];
          Object.assign(ch.rec, next);
        } else this.peers.push(next);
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

  markKeyChanged(peerId: string, candidate: JwkP256): PeerRecord | null {
    const p = this.byId(peerId);
    if (!p || !TRUSTED_STATES.has(p.state) || p.untrusted) return null;
    // A waiting candidate is never replaced by another key: the human may be comparing its words right now, and a
    // confirmation must pin exactly the key whose words were shown. It goes only by a confirmation, a request signed
    // with the pinned key (`dropKeyCandidate`) or removing the pair.
    const keyId = jwkThumbprint(candidate);
    if (p.state === "key-changed" && p.candidateKeyId && p.candidateKeyId !== keyId) return null;
    const from = p.state === "key-changed" ? (p.keyChangedFrom ?? "active") : p.state === "paused" ? "paused" : "active";
    return this.touch(p, { state: "key-changed", candidateKey: candidate, candidateKeyId: keyId, keyChangedFrom: from, role: "person", ownGrant: null });
  }

  async dropKeyCandidate(peerId: string): Promise<PeerRecord | null> {
    const p = this.byId(peerId);
    if (!p || p.state !== "key-changed") return null;
    // Restoring the state is raising: in effect only once it is on disk (PersistError otherwise, still key-changed).
    return this.commit({ rec: p, from: p.state,
      next: { ...p, state: p.keyChangedFrom ?? "active", candidateKey: null, candidateKeyId: null, keyChangedFrom: null, updatedAt: this.now() } });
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
    const expect = p.viaLink === true ? this.expected.get(p.peerId) : undefined;
    const linked = expect !== undefined && expect === keyId;
    const { owedInviteUntil: _owed, ...rest } = p;
    return this.guarded(guard, p, { ...rest, state: same || linked ? "active" : "unconfirmed", login, key, keyId, inviteId: null,
      ...(opts.version ? { peerVersion: opts.version } : {}), ...(expect !== undefined && !linked ? { linkKeyMismatch: true } : {}) });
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
    return this.change(p, { ...p, state: p.keyChangedFrom ?? "active", key: p.candidateKey, keyId: p.candidateKeyId, candidateKey: null, candidateKeyId: null,
      keyChangedFrom: null, role: "person", ownGrant: null });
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

  /** A pairing message owed to the other Mac (null clears it); written in the background, retried after a restart. */
  setOwed(peerId: string, patch: { owedAcceptUntil?: number | null; owedInviteUntil?: number | null }): void {
    const p = this.byId(peerId);
    if (!p) return;
    for (const [k, v] of Object.entries(patch)) {
      if (v === null || v === undefined) delete (p as unknown as Record<string, unknown>)[k];
      else (p as unknown as Record<string, unknown>)[k] = v;
    }
    void this.file.write(() => ({ v: 1, peers: this.peers }));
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

  remove(a: HumanApproval, peerId: string): void {
    const p = this.get(peerId);
    this.need(a, p.state === "invited-in" ? (a?.action === "decline" ? "decline" : "remove") : "remove", peerId);
    this.peers = this.peers.filter((o) => o !== p);
    this.expected.delete(peerId);
    this.save();
  }

  // ── invite links ──

  /** Joined by a link: the key id the answer must carry for the pair to become active without the code comparison. */
  expectKey(peerId: string, keyId: string): void { this.expected.set(peerId, keyId); }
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
  async createLink(a: HumanApproval): Promise<{ secret: string; expiresAt: number }> {
    this.need(a, "invite-link", "link");
    this.pruneLinks();
    const t = this.now();
    const secret = randomBytes(LINK_SECRET_BYTES).toString("base64url");
    const rec: LinkRecord = { id: `lnk_${randomBytes(8).toString("hex")}`, hash: sha256(secret).toString("hex"), createdAt: t, expiresAt: t + LINK_TTL_MS, usedAt: null, usedBy: null };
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
    const h = sha256(secret);
    const t = this.now();
    let hit: LinkRecord | null = null;
    for (const l of this.links) {
      const eq = timingSafeEqual(Buffer.from(l.hash, "hex"), h);
      if (eq && !hit) hit = l;
    }
    if (!hit) return "invalid";
    if (hit.usedAt !== null) return hit.usedBy === keyId ? "again" : "used";
    if (t >= hit.expiresAt) return "expired";
    hit.usedAt = t;
    hit.usedBy = keyId;
    await this.persistLinks();
    return "ok";
  }
}

export { sanitizeJwkP256 };
