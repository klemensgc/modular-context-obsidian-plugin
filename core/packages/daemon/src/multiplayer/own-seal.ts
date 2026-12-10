/** Multiplayer: seals of the role `own`, of the switch `ownControl`, of a trusted pair and of outgoing content, signed
 *  with the installation key.
 *
 *  `peers.json` and `config.json` are plain files; a process that can write them could add a role or turn the switch
 *  on. With `keyPolicy: "supervisor-only"` both count only with a seal made by the installation key (it lives in the
 *  app's keychain and reaches the service in memory). Payloads are canonical JSON with a separate domain tag, so one
 *  seal can never stand in for the other. Only the state "on" is sealed: no role and `ownControl:false` carry nothing.
 *  A new installation key (`Reset key…`) or a new key of the pair makes every old seal invalid by itself.
 *
 *  The seal of a pair also binds its trust state (active or paused; a changed key counts as the state it came from)
 *  and `alwaysOpenQuestions`. A seal over another state, or one from before states were sealed, still proves the pair
 *  itself: the pair is then read as paused with questions closed (a human resumes it), never as active.
 *
 *  Not closed here: restoring an old, genuinely sealed file after the role was dropped (a copy made before). The brake
 *  for that is a new installation key. */
import { verifyP256 } from "../remote/envelope";
import type { Signer } from "./signer";

export const OWN_GRANT_DOMAIN = "mp.own-grant.v1";
export const OWN_CONTROL_DOMAIN = "mp.own-control.v1";
export const PAIR_DOMAIN = "mp.pair.v1";
/** A trusted pair together with its trust state and `alwaysOpenQuestions`. */
export const PAIR_STATE_DOMAIN = "mp.pair.v2";
export const CONTENT_DOMAIN = "mp.content.v1";
/** The key a link named for an outgoing invite (joined by a link): the pair becomes active without the code comparison
 *  only if the other Mac answers with exactly this key, so the expectation is kept on disk only under this seal. */
export const EXPECT_DOMAIN = "mp.expect.v1";
/** Etap 2: the list of projects this Mac's agent may read for other people (sorted real paths). */
export const AGENT_PROJECTS_DOMAIN = "mp.agent-projects.v1";

export interface OwnGrant { v: 1; grantedAt: number; sig: string }
export interface OwnControlSeal { v: 1; sealedAt: number; sig: string }
/** A trusted pair: the human gave trust to exactly this key, login and address under this pair id; `v: 2` also binds
 *  the trust state and `alwaysOpenQuestions` (`v: 1` is read only, from earlier versions). */
export interface PairSeal { v: 1 | 2; sealedAt: number; sig: string }
/** Outgoing content (a question, an answer, a decline reason) approved by the human at the gesture. */
export interface ContentSeal { v: 1; sealedAt: number; sig: string }
/** The key a link named for an outgoing invite, bound to the pair id and that invite. */
export interface ExpectSeal { v: 1; sealedAt: number; sig: string }
export interface ExpectSubject { peerId: string; inviteId: string; keyId: string }

const SIG_RE = /^[A-Za-z0-9_-]{86}$/;

/** JSON with keys sorted at every level (the signed bytes do not depend on property order). */
export function canonicalJson(v: unknown): string {
  if (v === null || typeof v !== "object") return JSON.stringify(v);
  if (Array.isArray(v)) return `[${v.map(canonicalJson).join(",")}]`;
  const o = v as Record<string, unknown>;
  return `{${Object.keys(o).sort().map((k) => `${JSON.stringify(k)}:${canonicalJson(o[k])}`).join(",")}}`;
}

export interface GrantSubject { peerId: string; keyId: string | null; login: string | null }

export function grantPayload(selfKeyId: string, p: GrantSubject, grantedAt: number): string {
  return canonicalJson({ d: OWN_GRANT_DOMAIN, selfKeyId, peerId: p.peerId, peerKeyId: p.keyId, login: p.login, grantedAt });
}

export function controlPayload(selfKeyId: string, sealedAt: number): string {
  return canonicalJson({ d: OWN_CONTROL_DOMAIN, selfKeyId, value: true, sealedAt });
}

async function sign(signer: Signer, payload: string): Promise<string> {
  return Buffer.from(await signer.sign(Buffer.from(payload, "utf8"))).toString("base64url");
}

export async function sealOwnGrant(signer: Signer, p: GrantSubject, now: number): Promise<OwnGrant> {
  return { v: 1, grantedAt: now, sig: await sign(signer, grantPayload(signer.keyId(), p, now)) };
}

export async function sealOwnControl(signer: Signer, now: number): Promise<OwnControlSeal> {
  return { v: 1, sealedAt: now, sig: await sign(signer, controlPayload(signer.keyId(), now)) };
}

/** Etap 2: the list is sealed sorted, so the order on disk never matters. */
export function agentProjectsPayload(selfKeyId: string, projects: readonly string[], sealedAt: number): string {
  return canonicalJson({ d: AGENT_PROJECTS_DOMAIN, selfKeyId, projects: [...projects].sort(), sealedAt });
}

export async function sealAgentProjects(signer: Signer, projects: readonly string[], now: number): Promise<OwnControlSeal> {
  return { v: 1, sealedAt: now, sig: await sign(signer, agentProjectsPayload(signer.keyId(), projects, now)) };
}

/** The list carries a seal of this installation key over exactly these paths. */
export function agentProjectsSealValid(signer: Signer, projects: readonly string[], s: OwnControlSeal | null | undefined): boolean {
  if (!s || s.v !== 1 || !Number.isFinite(s.sealedAt) || typeof s.sig !== "string" || !SIG_RE.test(s.sig)) return false;
  return verifyP256(signer.publicJwk(), agentProjectsPayload(signer.keyId(), projects, s.sealedAt), s.sig);
}

export interface PairSubject { peerId: string; keyId: string | null; login: string | null; address: string }
/** What the seal of a pair binds besides its identity. */
export interface PairTrust { state: "active" | "paused"; open: boolean }
export interface PairStateSubject extends PairSubject {
  state: string; alwaysOpenQuestions?: boolean; keyChangedFrom?: string | null;
}

export function pairPayload(selfKeyId: string, p: PairSubject, sealedAt: number): string {
  return canonicalJson({ d: PAIR_DOMAIN, selfKeyId, peerId: p.peerId, keyId: p.keyId, login: p.login, address: p.address, sealedAt });
}

export function pairStatePayload(selfKeyId: string, p: PairSubject, t: PairTrust, sealedAt: number): string {
  return canonicalJson({ d: PAIR_STATE_DOMAIN, selfKeyId, peerId: p.peerId, keyId: p.keyId, login: p.login, address: p.address,
    state: t.state, alwaysOpenQuestions: t.open, sealedAt });
}

/** The trust state a seal binds: a changed key counts as the state it came from; null = a state that carries no trust. */
export function pairTrustOf(p: PairStateSubject): PairTrust | null {
  const s = p.state === "key-changed" ? (p.keyChangedFrom ?? "active") : p.state;
  return s === "active" || s === "paused" ? { state: s, open: p.alwaysOpenQuestions === true } : null;
}

/** What a content seal binds: the task, its pair, which field and the exact text (by hash). */
export interface ContentSubject { taskId: string; peerId: string; field: "quote" | "answer" | "decline"; hash: string }

export function contentPayload(selfKeyId: string, c: ContentSubject, sealedAt: number): string {
  return canonicalJson({ d: CONTENT_DOMAIN, selfKeyId, taskId: c.taskId, peerId: c.peerId, field: c.field, hash: c.hash, sealedAt });
}

/** Seals a pair with its current trust state (a state without trust is sealed as paused, which grants nothing). */
export async function sealPair(signer: Signer, p: PairStateSubject, now: number): Promise<PairSeal> {
  const t = pairTrustOf(p) ?? { state: "paused", open: false };
  return { v: 2, sealedAt: now, sig: await sign(signer, pairStatePayload(signer.keyId(), p, t, now)) };
}

export function expectPayload(selfKeyId: string, e: ExpectSubject, sealedAt: number): string {
  return canonicalJson({ d: EXPECT_DOMAIN, selfKeyId, peerId: e.peerId, inviteId: e.inviteId, keyId: e.keyId, sealedAt });
}

export async function sealExpect(signer: Signer, e: ExpectSubject, now: number): Promise<ExpectSeal> {
  return { v: 1, sealedAt: now, sig: await sign(signer, expectPayload(signer.keyId(), e, now)) };
}

/** The expectation carries a seal of this installation key for exactly this pair, invite and key. */
export function expectSealValid(signer: Signer, e: ExpectSubject, s: ExpectSeal | null | undefined): boolean {
  if (!sealShape(s)) return false;
  return verifyP256(signer.publicJwk(), expectPayload(signer.keyId(), e, s.sealedAt), s.sig);
}

/** Shape check for an expectation seal read from disk (the signature is checked separately). */
export function sanitizeExpectSeal(v: unknown): ExpectSeal | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  return sealShape(o) ? { v: 1, sealedAt: o.sealedAt, sig: o.sig } : null;
}

export async function sealContent(signer: Signer, c: ContentSubject, now: number): Promise<ContentSeal> {
  return { v: 1, sealedAt: now, sig: await sign(signer, contentPayload(signer.keyId(), c, now)) };
}

const sealShape = (s: { v?: unknown; sealedAt?: unknown; sig?: unknown } | null | undefined): s is { v: 1; sealedAt: number; sig: string } =>
  !!s && s.v === 1 && typeof s.sealedAt === "number" && Number.isFinite(s.sealedAt) && typeof s.sig === "string" && SIG_RE.test(s.sig);
const pairSealShape = (s: { v?: unknown; sealedAt?: unknown; sig?: unknown } | null | undefined): s is PairSeal =>
  !!s && (s.v === 1 || s.v === 2) && typeof s.sealedAt === "number" && Number.isFinite(s.sealedAt) && typeof s.sig === "string" && SIG_RE.test(s.sig);

const PAIR_TRUSTS: readonly PairTrust[] = [{ state: "active", open: false }, { state: "active", open: true },
  { state: "paused", open: false }, { state: "paused", open: true }];

/** What the seal of a pair proves: `state` = this installation key sealed the pair with its current key, login,
 *  address, trust state and `alwaysOpenQuestions`; `pair` = it sealed the pair itself, but over another state or before
 *  states were sealed (read as paused); `none` = no valid seal of this key. */
export function pairSealCheck(signer: Signer, p: PairStateSubject & { pairSeal?: PairSeal | null }): "state" | "pair" | "none" {
  const s = p.pairSeal;
  if (!pairSealShape(s) || !p.keyId || !p.login) return "none";
  if (s.v === 1) return verifyP256(signer.publicJwk(), pairPayload(signer.keyId(), p, s.sealedAt), s.sig) ? "pair" : "none";
  const now = pairTrustOf(p);
  if (now && verifyP256(signer.publicJwk(), pairStatePayload(signer.keyId(), p, now, s.sealedAt), s.sig)) return "state";
  const other = PAIR_TRUSTS.some((t) => (!now || t.state !== now.state || t.open !== now.open)
    && verifyP256(signer.publicJwk(), pairStatePayload(signer.keyId(), p, t, s.sealedAt), s.sig));
  return other ? "pair" : "none";
}

/** The pair carries a seal of this installation key for its current key, login, address and trust state. */
export function pairSealValid(signer: Signer, p: PairStateSubject & { pairSeal?: PairSeal | null }): boolean {
  return pairSealCheck(signer, p) === "state";
}

export function contentSealValid(signer: Signer, c: ContentSubject, s: ContentSeal | null | undefined): boolean {
  if (!sealShape(s)) return false;
  return verifyP256(signer.publicJwk(), contentPayload(signer.keyId(), c, s.sealedAt), s.sig);
}

/** Shape check for a pair seal read from disk (the signature is checked separately). */
export function sanitizeSeal(v: unknown): PairSeal | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  return pairSealShape(o) ? { v: o.v as 1 | 2, sealedAt: o.sealedAt as number, sig: o.sig as string } : null;
}

/** The role of this pair carries a seal of this installation key for its current pinned key and login. */
export function ownGrantValid(signer: Signer, p: GrantSubject & { ownGrant?: OwnGrant | null }): boolean {
  const g = p.ownGrant;
  if (!g || g.v !== 1 || !Number.isFinite(g.grantedAt) || typeof g.sig !== "string" || !SIG_RE.test(g.sig)) return false;
  if (!p.keyId || !p.login) return false;
  return verifyP256(signer.publicJwk(), grantPayload(signer.keyId(), p, g.grantedAt), g.sig);
}

/** The switch carries a seal of this installation key. */
export function ownControlSealValid(signer: Signer, s: OwnControlSeal | null | undefined): boolean {
  if (!s || s.v !== 1 || !Number.isFinite(s.sealedAt) || typeof s.sig !== "string" || !SIG_RE.test(s.sig)) return false;
  return verifyP256(signer.publicJwk(), controlPayload(signer.keyId(), s.sealedAt), s.sig);
}

/** Shape check for a seal read from disk (the signature is checked separately). */
export function sanitizeOwnGrant(v: unknown): OwnGrant | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  return o.v === 1 && typeof o.grantedAt === "number" && Number.isFinite(o.grantedAt) && typeof o.sig === "string" && SIG_RE.test(o.sig)
    ? { v: 1, grantedAt: o.grantedAt, sig: o.sig } : null;
}

export function sanitizeOwnControlSeal(v: unknown): OwnControlSeal | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  return o.v === 1 && typeof o.sealedAt === "number" && Number.isFinite(o.sealedAt) && typeof o.sig === "string" && SIG_RE.test(o.sig)
    ? { v: 1, sealedAt: o.sealedAt, sig: o.sig } : null;
}
