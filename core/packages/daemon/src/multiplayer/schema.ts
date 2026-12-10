/** Multiplayer: hand-written validators (no dependencies) for everything that comes from the network or from local
 *  routes. Unknown fields are rejected, every string has a length limit, text must be NFC without control
 *  characters (except \n and \t) and without bidirectional overrides that could disguise a card. */
import { sanitizeJwkP256, type JwkP256 } from "../remote/state-schema";
import {
  ADDRESS_MAX, ATTACHMENT_MAX, ATTACHMENT_MEDIA_TYPES, CHAIN_DEPTH_MAX, DISPLAY_NAME_MAX, EXT_MP, EXT_OWN, EXT_SIG, FILENAME_MAX, ID_MAX, LINK_MAX, LINK_PREFIX,
  AGENT_PROJECTS_MAX, LINK_TTL_MS, LOGIN_MAX, MP_PROTOCOL, MP_PROTOCOL_MAX, MP_PROTOCOL_MIN, OWN_TEXT_MAX, QUOTE_MAX, WIRE_FORMAT_SINCE,
} from "./constants";
import { sanitizeExpectSeal, sanitizeOwnControlSeal, sanitizeOwnGrant, sanitizeSeal } from "./own-seal";
import { sha256hex } from "./signature";
import { REQUEST_KINDS, type AttachmentRecord, type MpConfig, type PeerRecord, type RemovalRecord, type RequestKind } from "./types";

export type Obj = Record<string, unknown>;
export const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const onlyKeys = (o: Obj, keys: readonly string[]): boolean => Object.keys(o).every((k) => keys.includes(k));

export class SchemaError extends Error {
  constructor(readonly field: string) { super(`invalid field: ${field}`); }
}
const fail = (field: string): never => { throw new SchemaError(field); };

/** The one list of characters that never pass in text from another person, on the way in and when the sender reads
 *  it back: C0 controls (\n and \t only in multi-line fields), C1, the Arabic letter mark, zero-width and direction
 *  marks, line and paragraph separators, direction embeddings and overrides, the word joiner and invisible operators,
 *  direction isolates, the byte order mark and the tag block. */
export const UNSAFE_CHARS = "\\u0000-\\u0008\\u000b-\\u001f\\u007f-\\u009f\\u061c\\u200b-\\u200f\\u2028-\\u202e\\u2060-\\u2069\\ufeff\\u{e0000}-\\u{e007f}";
const UNSAFE_MULTI = new RegExp(`[${UNSAFE_CHARS}]`, "u");
const UNSAFE_LINE = new RegExp(`[\\n\\t${UNSAFE_CHARS}]`, "u");
const UNSAFE_MULTI_ALL = new RegExp(`[${UNSAFE_CHARS}]`, "gu");
const UNSAFE_LINE_ALL = new RegExp(`[\\n\\t${UNSAFE_CHARS}]`, "gu");

/** Text from the other Mac as the sender stores and shows it: every character of the list becomes U+FFFD. */
export function scrubRemote(v: string, opts: { singleLine?: boolean } = {}): string {
  return v.replace(opts.singleLine ? UNSAFE_LINE_ALL : UNSAFE_MULTI_ALL, "\ufffd");
}

/** Safe text: string, NFC, length 1..max (UTF-16 units), no character of `UNSAFE_CHARS` (single line: no \n, \t). */
export function safeText(v: unknown, max: number, field: string, opts: { allowEmpty?: boolean; singleLine?: boolean } = {}): string {
  if (typeof v !== "string") return fail(field);
  if (!opts.allowEmpty && v.length === 0) return fail(field);
  if (v.length > max) return fail(field);
  if (v.normalize("NFC") !== v) return fail(field);
  if ((opts.singleLine ? UNSAFE_LINE : UNSAFE_MULTI).test(v)) return fail(field);
  return v;
}

export const ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
export const PEER_ID_RE = /^peer_[0-9a-f]{16}$/;
export const INVITE_ID_RE = /^[A-Za-z0-9_-]{22}$/;
const LOGIN_RE = /^[A-Za-z0-9._%+@:-]{1,128}$/;

export function sanitizeLogin(v: unknown): string | null {
  if (typeof v !== "string" || v.length === 0 || v.length > LOGIN_MAX || !LOGIN_RE.test(v)) return null;
  return v;
}

/** Peer address: `https://<host>.ts.net[:port]` (no path); in a sandbox also `http://127.0.0.1:<47960-47999>`. */
export function sanitizeAddress(v: unknown, opts: { sandbox?: boolean } = {}): string | null {
  if (typeof v !== "string" || v.length > ADDRESS_MAX) return null;
  let u: URL;
  try { u = new URL(v); } catch { return null; }
  if (u.username || u.password || u.search || u.hash || (u.pathname !== "/" && u.pathname !== "")) return null;
  const origin = u.origin;
  if (v !== origin && v !== `${origin}/`) return null;
  if (u.protocol === "https:" && /^[a-z0-9-]{1,63}(?:\.[a-z0-9-]{1,63})*\.ts\.net$/.test(u.hostname)) return origin;
  if (opts.sandbox && u.protocol === "http:" && u.hostname === "127.0.0.1") {
    const port = Number(u.port);
    if (port >= 47960 && port <= 47999) return origin;
  }
  return null;
}

/** `host[:port]` of an address, as used for `Host` and `@authority`. */
export function authorityOf(address: string): string {
  const u = new URL(address);
  return u.host.toLowerCase();
}

export function sanitizeDisplayName(v: unknown): string | null {
  try { return safeText(v, DISPLAY_NAME_MAX, "displayName", { singleLine: true }).trim() || null; } catch { return null; }
}

// ── Network: SendMessageRequest (plan §4.1) ──

export interface MpMeta {
  kind: RequestKind;
  senderTaskId: string;
  ttlSeconds: number;
  returnContext: { hasReturnTo: boolean };
  chain: { depth: number; parentLogin: string | null } | null;
  sentAt: number;
  /** own-prompt only (stage 1c): the session on the target Mac. */
  own: { sid: string } | null;
  /** The sender only asks for the task this messageId already made (a cancel after a send whose answer was lost):
   *  the recipient returns it and never creates one. */
  probe: boolean;
  /** Protocol 2: a marker the app shows next to the text (`update` = "please update modularOS"); null = none. Sent only
   *  to a pair that said it speaks protocol 2 (protocol 1 refuses any key it does not know). */
  note: MpNote | null;
}

/** The one value of the optional `note` of a request. */
export type MpNote = "update";

export interface ValidSendMessage {
  messageId: string;
  quote: string;
  attachment: AttachmentRecord | null;
  referenceTaskIds: string[];
  meta: MpMeta;
}

function decodeUtf8Strict(buf: Buffer): string | null {
  try { return new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch { return null; }
}

function attachmentFromPart(p: Obj): AttachmentRecord {
  if (!onlyKeys(p, ["text", "raw", "filename", "mediaType", "metadata"]) || p.metadata !== undefined) return fail("parts[1]");
  const mediaType = typeof p.mediaType === "string" ? p.mediaType : fail("parts[1].mediaType");
  if (!ATTACHMENT_MEDIA_TYPES.has(mediaType)) return fail("parts[1].mediaType");
  let text: string;
  let filename: string;
  if (typeof p.raw === "string" && p.text === undefined) {
    if (!/^[A-Za-z0-9+/]*={0,2}$/.test(p.raw) || p.raw.length > Math.ceil(ATTACHMENT_MAX / 3) * 4) return fail("parts[1].raw");
    const buf = Buffer.from(p.raw, "base64");
    if (buf.length > ATTACHMENT_MAX || buf.length === 0) return fail("parts[1].raw");
    const t = decodeUtf8Strict(buf);
    if (t === null || t.includes("\u0000")) return fail("parts[1].raw");
    text = t;
    filename = typeof p.filename === "string" && p.filename.length >= 1 && p.filename.length <= FILENAME_MAX && !/[/\\\u0000]/.test(p.filename)
      && p.filename !== "." && p.filename !== ".." ? p.filename : fail("parts[1].filename");
    safeText(filename, FILENAME_MAX, "parts[1].filename", { singleLine: true });
  } else if (typeof p.text === "string" && p.raw === undefined && mediaType === "text/x-diff") {
    if (Buffer.byteLength(p.text, "utf8") > ATTACHMENT_MAX || p.text.length === 0 || p.text.includes("\u0000")) return fail("parts[1].text");
    text = p.text;
    filename = p.filename === undefined || p.filename === "" ? "changes.diff"
      : (typeof p.filename === "string" && p.filename.length <= FILENAME_MAX && !/[/\\\u0000]/.test(p.filename) ? p.filename : fail("parts[1].filename"));
  } else return fail("parts[1]");
  if (/[‪-‮⁦-⁩]/.test(text)) return fail("parts[1].bidi");
  return { filename, mediaType, bytes: Buffer.byteLength(text, "utf8"), sha256: sha256hex(text), text };
}

const OWN_SID_RE = /^[A-Za-z0-9_-]{8,128}$/;

function parseMeta(v: unknown, ownExt: boolean): MpMeta {
  if (!isObj(v) || !onlyKeys(v, ["kind", "senderTaskId", "ttlSeconds", "returnContext", "chain", "sentAt", "own", "probe", "note"])) return fail("metadata");
  // own-prompt exists only with the own-control extension, and the extension only with an own-prompt.
  const kind = ownExt ? (v.kind === "own-prompt" ? "own-prompt" as const : fail("metadata.kind"))
    : REQUEST_KINDS.includes(v.kind as RequestKind) ? v.kind as RequestKind : fail("metadata.kind");
  let own: MpMeta["own"] = null;
  if (kind === "own-prompt") {
    const o = v.own;
    if (!isObj(o) || !onlyKeys(o, ["sid"]) || typeof o.sid !== "string" || !OWN_SID_RE.test(o.sid)) return fail("metadata.own");
    own = { sid: o.sid };
  } else if (v.own !== undefined) return fail("metadata.own");
  const senderTaskId = typeof v.senderTaskId === "string" && ID_RE.test(v.senderTaskId) ? v.senderTaskId : fail("metadata.senderTaskId");
  const ttlSeconds = typeof v.ttlSeconds === "number" && Number.isSafeInteger(v.ttlSeconds) && v.ttlSeconds > 0 && v.ttlSeconds <= 86400 ? v.ttlSeconds : fail("metadata.ttlSeconds");
  const rc = v.returnContext;
  if (!isObj(rc) || !onlyKeys(rc, ["hasReturnTo"]) || typeof rc.hasReturnTo !== "boolean") return fail("metadata.returnContext");
  let chain: MpMeta["chain"] = null;
  if (v.chain !== undefined && v.chain !== null) {
    const c = v.chain;
    if (!isObj(c) || !onlyKeys(c, ["depth", "parentLogin"])) return fail("metadata.chain");
    const depth = typeof c.depth === "number" && Number.isSafeInteger(c.depth) && c.depth >= 1 && c.depth <= CHAIN_DEPTH_MAX ? c.depth : fail("metadata.chain.depth");
    const parentLogin = c.parentLogin === undefined || c.parentLogin === null ? null : (sanitizeLogin(c.parentLogin) ?? fail("metadata.chain.parentLogin"));
    chain = { depth, parentLogin };
  }
  const sentAt = typeof v.sentAt === "number" && Number.isSafeInteger(v.sentAt) && v.sentAt > 0 ? v.sentAt : fail("metadata.sentAt");
  if (kind === "own-prompt" && chain !== null) return fail("metadata.chain");
  if (v.probe !== undefined && v.probe !== true) return fail("metadata.probe");
  // A request between people only (never an own-prompt): the single value `update`. It means something only on a
  // question to the person (the request to update); on any other kind it is read and dropped (never shown as an update
  // card), rather than refused: a refusal would read as "needs an update" on the sending side.
  if (v.note !== undefined && (v.note !== "update" || kind === "own-prompt")) return fail("metadata.note");
  return { kind, senderTaskId, ttlSeconds, returnContext: { hasReturnTo: rc.hasReturnTo }, chain, sentAt, own, probe: v.probe === true,
    note: v.note === "update" && kind === "ask-person" ? "update" : null };
}

/** Validates the raw JSON body of `POST /a2a/v1/message:send`. Throws SchemaError(field). */
export function parseSendMessage(body: unknown): ValidSendMessage {
  if (!isObj(body) || !onlyKeys(body, ["message", "configuration", "tenant"])) return fail("request");
  if (body.tenant !== undefined && body.tenant !== "") return fail("tenant");
  if (body.configuration !== undefined) {
    const c = body.configuration;
    if (!isObj(c) || !onlyKeys(c, ["returnImmediately", "historyLength", "acceptedOutputModes"])) return fail("configuration");
    if (c.returnImmediately !== undefined && typeof c.returnImmediately !== "boolean") return fail("configuration.returnImmediately");
    if (c.historyLength !== undefined && (typeof c.historyLength !== "number" || !Number.isSafeInteger(c.historyLength) || c.historyLength < 0)) return fail("configuration.historyLength");
    if (c.acceptedOutputModes !== undefined && (!Array.isArray(c.acceptedOutputModes) || c.acceptedOutputModes.length > 8
      || c.acceptedOutputModes.some((m) => typeof m !== "string" || m.length > 64))) return fail("configuration.acceptedOutputModes");
  }
  const m = body.message;
  if (!isObj(m) || !onlyKeys(m, ["messageId", "role", "parts", "metadata", "extensions", "referenceTaskIds", "contextId", "taskId"])) return fail("message");
  if (m.contextId !== undefined) return fail("message.contextId");
  if (m.taskId !== undefined) return fail("message.taskId");
  const messageId = typeof m.messageId === "string" && ID_RE.test(m.messageId) ? m.messageId : fail("message.messageId");
  if (m.role !== "ROLE_USER") return fail("message.role");
  const ext = m.extensions;
  if (!Array.isArray(ext) || !ext.includes(EXT_MP) || !ext.includes(EXT_SIG) || new Set(ext).size !== ext.length
    || !(ext.length === 2 || (ext.length === 3 && ext.includes(EXT_OWN)))) return fail("message.extensions");
  const ownExt = ext.length === 3;
  let referenceTaskIds: string[] = [];
  if (m.referenceTaskIds !== undefined) {
    const r = m.referenceTaskIds;
    if (!Array.isArray(r) || r.length > 1 || r.some((x) => typeof x !== "string" || x.length > ID_MAX || !ID_RE.test(x))) return fail("message.referenceTaskIds");
    referenceTaskIds = r as string[];
  }
  const parts = m.parts;
  if (!Array.isArray(parts) || parts.length < 1 || parts.length > 2) return fail("message.parts");
  const p0 = parts[0];
  if (!isObj(p0) || !onlyKeys(p0, ["text", "mediaType"]) || (p0.mediaType !== undefined && p0.mediaType !== "text/plain")) return fail("parts[0]");
  const quote = safeText(p0.text, ownExt ? OWN_TEXT_MAX : QUOTE_MAX, "parts[0].text");
  const attachment = parts.length === 2 ? (isObj(parts[1]) ? attachmentFromPart(parts[1]) : fail("parts[1]")) : null;
  const md = m.metadata;
  if (!isObj(md) || !onlyKeys(md, [EXT_MP]) || !(EXT_MP in md)) return fail("message.metadata");
  const meta = parseMeta(md[EXT_MP], ownExt);
  // An own-prompt carries no file, no chain and no reference to another task (it can never stand in for a person's request).
  if (meta.kind === "own-prompt" && (attachment || referenceTaskIds.length)) return fail("own");
  if (meta.kind === "review-attachment" && !attachment) return fail("attachment-required");
  if ((meta.chain !== null) !== (referenceTaskIds.length === 1)) return fail("chain");
  return { messageId, quote, attachment, referenceTaskIds, meta };
}

// ── Network: pairing (plan §4.4, plus the invite id) ──

/** `link`: the secret of an invite link of the receiving Mac (only on `pair`, only when this Mac joins by a link). */
export interface PairBody { displayName: string; address: string; key: JwkP256; invite: string; version: string | null; link?: string }

/** A link secret: 32 random bytes in base64url. */
export const LINK_SECRET_RE = /^[A-Za-z0-9_-]{43}$/;
const KEY_ID_RE = /^[A-Za-z0-9_-]{43}$/;
/** A link names only a Tailscale address, in the one form the app writes (`https://<host>.ts.net[:port]`, no 443). */
const LINK_ADDRESS_RE = /^https:\/\/[a-z0-9-]{1,63}(?:\.[a-z0-9-]{1,63})*\.ts\.net(?::[1-9][0-9]{0,4})?$/;

const VERSION_RE = /^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$/;
/** Version of the other side's service (data only); anything else is dropped. */
export function sanitizeVersion(v: unknown): string | null {
  return typeof v === "string" && VERSION_RE.test(v) ? v : null;
}

export function parsePairBody(body: unknown, opts: { sandbox?: boolean; link?: boolean } = {}): PairBody {
  if (!isObj(body) || !onlyKeys(body, ["v", "displayName", "address", "key", "invite", "words", "version", ...(opts.link ? ["link"] : [])])) return fail("pair");
  if (body.link !== undefined && (typeof body.link !== "string" || !LINK_SECRET_RE.test(body.link))) return fail("link");
  if (body.version !== undefined && sanitizeVersion(body.version) === null) return fail("version");
  if (body.v !== 1) return fail("v");
  const displayName = sanitizeDisplayName(body.displayName) ?? fail("displayName");
  const address = sanitizeAddress(body.address, opts) ?? fail("address");
  const key = sanitizeJwkP256(body.key) ?? fail("key");
  const invite = typeof body.invite === "string" && INVITE_ID_RE.test(body.invite) ? body.invite : fail("invite");
  return { displayName, address, key, invite, version: sanitizeVersion(body.version), ...(typeof body.link === "string" ? { link: body.link } : {}) };
}

// ── Invite links ──

/** What an invite link carries: the address, name and key id of the Mac that made it, its one-time secret and when
 *  it expires. Nothing else (no private key, no login). */
export interface InviteLink { address: string; displayName: string; keyId: string; secret: string; expiresAt: number }

/** The text of a link: `modularos://join#v1.` + base64url of `{"v":1,"a":…,"n":…,"k":…,"t":…,"e":…}`. */
export function encodeInviteLink(l: InviteLink): string {
  const json = JSON.stringify({ v: 1, a: l.address, n: l.displayName, k: l.keyId, t: l.secret, e: l.expiresAt });
  return LINK_PREFIX + Buffer.from(json, "utf8").toString("base64url");
}

/** Reads a link pasted on the joining Mac. Refuses (SchemaError `link…`) anything but exactly that shape: another
 *  version, an address outside `*.ts.net`, a field too long, an extra field, control characters, a time already past
 *  `now` (`link.expired`) or too far ahead. The app's decoder (`MultiplayerInviteLink.swift`) refuses the same. */
export function parseInviteLink(v: unknown, now: number): InviteLink {
  if (typeof v !== "string" || v.length > LINK_MAX || !v.startsWith(LINK_PREFIX)) return fail("link");
  const enc = v.slice(LINK_PREFIX.length);
  if (!/^[A-Za-z0-9_-]{1,1000}$/.test(enc)) return fail("link");
  let o: unknown;
  try {
    const text = new TextDecoder("utf-8", { fatal: true }).decode(Buffer.from(enc, "base64url"));
    o = JSON.parse(text);
  } catch { return fail("link"); }
  if (!isObj(o) || Object.keys(o).length !== 6 || !onlyKeys(o, ["v", "a", "n", "k", "t", "e"])) return fail("link");
  if (o.v !== 1) return fail("link.v");
  const address = typeof o.a === "string" && LINK_ADDRESS_RE.test(o.a) && !o.a.endsWith(":443") && sanitizeAddress(o.a) === o.a ? o.a : fail("link.a");
  const port = /:(\d+)$/.exec(address);
  if (port && Number(port[1]) > 65535) return fail("link.a");
  const displayName = typeof o.n === "string" && sanitizeDisplayName(o.n) === o.n ? o.n : fail("link.n");
  const keyId = typeof o.k === "string" && KEY_ID_RE.test(o.k) ? o.k : fail("link.k");
  const secret = typeof o.t === "string" && LINK_SECRET_RE.test(o.t) ? o.t : fail("link.t");
  const expiresAt = typeof o.e === "number" && Number.isSafeInteger(o.e) && o.e > 0 ? o.e : fail("link.e");
  if (expiresAt <= now) return fail("link.expired");
  // A link is made for LINK_TTL_MS; one that claims much more was not made by this service (an hour of clock skew is allowed).
  if (expiresAt > now + LINK_TTL_MS + 60 * 60 * 1000) return fail("link.e");
  return { address, displayName, keyId, secret, expiresAt };
}

// ── Disk records (own files; light shape checks) ──

/** A pair as read from `peers.json`. Local test addresses pass only with `sandbox` (a test service). */
export function sanitizePeerRecord(v: unknown, opts: { sandbox?: boolean } = {}): PeerRecord | null {
  if (!isObj(v)) return null;
  if (typeof v.peerId !== "string" || !PEER_ID_RE.test(v.peerId)) return null;
  const states = ["invited-out", "invited-in", "unconfirmed", "active", "paused", "key-changed"];
  if (!states.includes(v.state as string)) return null;
  const key = v.key === null ? null : sanitizeJwkP256(v.key);
  if (v.key !== null && !key) return null;
  const login = v.login === null ? null : sanitizeLogin(v.login);
  const address = sanitizeAddress(v.address, { sandbox: opts.sandbox === true });
  const displayName = sanitizeDisplayName(v.displayName);
  if (!address || !displayName || (v.login !== null && !login)) return null;
  const candidateKey = v.candidateKey ? sanitizeJwkP256(v.candidateKey) : null;
  const repairInviteId = key && typeof v.repairInviteId === "string" && INVITE_ID_RE.test(v.repairInviteId)
    && (v.state === "active" || v.state === "paused") ? v.repairInviteId : null;
  return {
    peerId: v.peerId, login, displayName, address, key, keyId: typeof v.keyId === "string" ? v.keyId : null,
    candidateKey, candidateKeyId: typeof v.candidateKeyId === "string" ? v.candidateKeyId : null,
    keyChangedFrom: v.keyChangedFrom === "paused" ? "paused" : v.keyChangedFrom === "active" ? "active" : null,
    state: v.state as PeerRecord["state"], alwaysOpenQuestions: v.alwaysOpenQuestions === true,
    // Etap 2: answers of the agent wait for review (a literal true only).
    ...(v.holdAnswers === true ? { holdAnswers: true } : {}),
    inviteId: typeof v.inviteId === "string" && INVITE_ID_RE.test(v.inviteId) ? v.inviteId : null,
    createdAt: Number(v.createdAt) || 0, updatedAt: Number(v.updatedAt) || 0, createdVia: v.createdVia === "human" ? "human" : "invite",
    // `own` survives a reload only on an active or paused pair with a pinned key (anything else is a person).
    role: v.role === "own" && key && (v.state === "active" || v.state === "paused") ? "own" : "person",
    ...(v.role === "own" && key && (v.state === "active" || v.state === "paused") && sanitizeOwnGrant(v.ownGrant) ? { ownGrant: sanitizeOwnGrant(v.ownGrant) } : {}),
    ...(sanitizeSeal(v.pairSeal) ? { pairSeal: sanitizeSeal(v.pairSeal) } : {}),
    ...((v.pausedBy === "update" || v.pausedBy === "check") && (v.state === "paused" || (v.state === "key-changed" && v.keyChangedFrom === "paused"))
      ? { pausedBy: v.pausedBy } : {}),
    ...(v.untrusted === true ? { untrusted: true } : {}),
    ...(v.untrusted === true && (v.untrustedBy === "update" || v.untrustedBy === "check") ? { untrustedBy: v.untrustedBy } : {}),
    ...(sanitizeVersion(v.peerVersion) ? { peerVersion: sanitizeVersion(v.peerVersion) } : {}),
    ...(typeof v.owedAcceptUntil === "number" && Number.isSafeInteger(v.owedAcceptUntil) ? { owedAcceptUntil: v.owedAcceptUntil } : {}),
    ...(typeof v.owedInviteUntil === "number" && Number.isSafeInteger(v.owedInviteUntil) ? { owedInviteUntil: v.owedInviteUntil } : {}),
    ...(v.viaLink === true ? { viaLink: true } : {}),
    ...(v.linkKeyMismatch === true && v.state === "unconfirmed" ? { linkKeyMismatch: true } : {}),
    ...(protocolNumber(v.peerProtocol) !== null ? { peerProtocol: protocolNumber(v.peerProtocol)! } : {}),
    ...(protocolNumber(v.peerProtocolMin) !== null ? { peerProtocolMin: protocolNumber(v.peerProtocolMin)! } : {}),
    // The key a link named, sealed (checked against the installation key by the trust store); only on an invite out.
    // An open repair exchange (etap 1): only on a pair that keeps a key, with its sealed expected key.
    ...(repairInviteId ? { repairInviteId } : {}),
    ...(repairInviteId && safeTimeOf(v.repairSentAt) !== null ? { repairSentAt: safeTimeOf(v.repairSentAt)! } : {}),
    ...((v.state === "invited-out" || repairInviteId) && typeof v.expectKeyId === "string" && KEY_ID_RE.test(v.expectKeyId) && sanitizeExpectSeal(v.expectSeal)
      ? { expectKeyId: v.expectKeyId, expectSeal: sanitizeExpectSeal(v.expectSeal)! } : {}),
    // Etap 5: an invite from the list of the same network (only on an invite out; the account the app confirmed), and
    // the invite that offered a waiting candidate key (only while a candidate waits).
    ...(v.viaTailnet === true && v.state === "invited-out" ? { viaTailnet: true } : {}),
    ...(v.viaTailnet === true && v.state === "invited-out" && sanitizeLogin(v.tsLogin) ? { tsLogin: sanitizeLogin(v.tsLogin)! } : {}),
    ...(v.state === "key-changed" && candidateKey && typeof v.candidateInviteId === "string" && INVITE_ID_RE.test(v.candidateInviteId)
      ? { candidateInviteId: v.candidateInviteId } : {}),
    // The other Mac said goodbye (etap 1; display and a stop of the automatic repair, never trust).
    ...(isObj(v.gone) && v.gone.by === "peer" && safeTimeOf(v.gone.at) !== null ? { gone: { by: "peer" as const, at: safeTimeOf(v.gone.at)! } } : {}),
  };
}

const safeTimeOf = (v: unknown): number | null => (typeof v === "number" && Number.isSafeInteger(v) && v >= 0 ? v : null);

/** A removal record as read from `peers.json` (`removed`); anything else = null. */
export function sanitizeRemoval(v: unknown, opts: { sandbox?: boolean } = {}): RemovalRecord | null {
  if (!isObj(v)) return null;
  const login = sanitizeLogin(v.login);
  const address = sanitizeAddress(v.address, { sandbox: opts.sandbox === true });
  const at = safeTimeOf(v.at);
  if (!login || !address || at === null || typeof v.keyId !== "string" || !KEY_ID_RE.test(v.keyId)) return null;
  const until = safeTimeOf(v.byeOwedUntil);
  const key = until !== null && v.key ? sanitizeJwkP256(v.key) : null;
  return { login, keyId: v.keyId, address, at, ...(until !== null && key ? { byeOwedUntil: until, key } : {}) };
}

// ── Protocol number (unsigned hint, see `MP_PROTOCOL`) ──

/** A protocol number as stored: an integer 1..999; anything else = null. */
export function protocolNumber(v: unknown): number | null {
  return typeof v === "number" && Number.isSafeInteger(v) && v >= 1 && v <= MP_PROTOCOL_MAX ? v : null;
}

/** The protocol a header says: digits only, 1..999; no header or anything else reads as 1 (every build up to 2.6.1). */
export function protocolFromHeader(v: unknown): number {
  return typeof v === "string" && /^[0-9]{1,3}$/.test(v) ? protocolNumber(Number(v)) ?? 1 : 1;
}

/** The lowest protocol the other side still talks to, from its header; null = not said (protocol 1 says nothing). */
export function protocolMinFromHeader(v: unknown): number | null {
  return typeof v === "string" && /^[0-9]{1,3}$/.test(v) ? protocolNumber(Number(v)) : null;
}

/** `X.Y.Z[-pre.release][+build]` in semantic versioning order (the app's `ReleaseVersion`): -1, 0, 1, or null when
 *  either side is not a version. */
export function compareVersions(a: string, b: string): -1 | 0 | 1 | null {
  const parse = (s: string): { core: number[]; pre: string[] } | null => {
    const m = /^v?([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(?:-([0-9A-Za-z.-]{1,64}))?(?:\+.*)?$/.exec(s.trim());
    if (!m) return null;
    const pre = m[4] === undefined ? [] : m[4].split(".");
    if (pre.some((x) => x === "" || x.length > 32)) return null;
    return { core: [Number(m[1]), Number(m[2]), Number(m[3])], pre };
  };
  const x = parse(a), y = parse(b);
  if (!x || !y) return null;
  for (let i = 0; i < 3; i++) if (x.core[i] !== y.core[i]) return x.core[i] < y.core[i] ? -1 : 1;
  if (!x.pre.length || !y.pre.length) return x.pre.length === y.pre.length ? 0 : x.pre.length ? -1 : 1;
  for (let i = 0; i < Math.min(x.pre.length, y.pre.length); i++) {
    const p = x.pre[i], q = y.pre[i];
    if (p === q) continue;
    const pn = /^[0-9]+$/.test(p), qn = /^[0-9]+$/.test(q);
    if (pn && qn) return Number(p) < Number(q) ? -1 : 1;
    if (pn !== qn) return pn ? -1 : 1;
    return p < q ? -1 : 1;
  }
  return x.pre.length === y.pre.length ? 0 : x.pre.length < y.pre.length ? -1 : 1;
}

/** Which side needs an update before the two Macs can talk (null = none, or not a pair yet): `they` = the other Mac
 *  speaks a protocol below `MP_PROTOCOL_MIN`, or nothing told its protocol yet and its version (as said at pairing) is
 *  older than `WIRE_FORMAT_SINCE` or unreadable; `you` = the lowest protocol the other Mac still talks to is above
 *  `MP_PROTOCOL`. A protocol learned from the other Mac always wins over the version kept since pairing. A pair with no
 *  version at all says nothing (every build since the first Multiplayer sends one at pairing, so such a record was not
 *  made by a pairing): no guess. */
export function needsUpdate(p: Pick<PeerRecord, "key" | "state" | "peerProtocol" | "peerProtocolMin" | "peerVersion">): "they" | "you" | null {
  if (!p.key || p.state === "invited-out" || p.state === "invited-in") return null;
  if (typeof p.peerProtocolMin === "number" && p.peerProtocolMin > MP_PROTOCOL) return "you";
  if (typeof p.peerProtocol === "number") return p.peerProtocol < MP_PROTOCOL_MIN ? "they" : null;
  const v = p.peerVersion ?? null;
  if (!v) return null;
  const c = compareVersions(v, WIRE_FORMAT_SINCE);
  return c === null || c < 0 ? "they" : null;
}

export function sanitizeConfig(v: unknown): MpConfig {
  const o = isObj(v) ? v : {};
  const seal = o.ownControl === true ? sanitizeOwnControlSeal(o.ownControlSeal) : null;
  const projects = sanitizeAgentProjects(o.agentProjects);
  const projectsSeal = projects && projects.length ? sanitizeOwnControlSeal(o.agentProjectsSeal) : null;
  return { v: 1, acceptRequests: o.acceptRequests !== false, reviewAnswers: o.reviewAnswers === true, ownControl: o.ownControl === true,
    ...(seal ? { ownControlSeal: seal } : {}),
    // Etap 2: the list of projects the agent may read for others (absolute paths, no duplicates; anything else = none).
    ...(projects && projects.length ? { agentProjects: projects } : {}), ...(projectsSeal ? { agentProjectsSeal: projectsSeal } : {}),
    ...(o.agentV === 1 ? { agentV: 1 as const } : {}) };
}

/** The list "What my agent may read for others" as read from disk: absolute paths without `..`, control characters
 *  or duplicates, at most AGENT_PROJECTS_MAX; any other shape = null (the list reads as empty). */
export function sanitizeAgentProjects(v: unknown): string[] | null {
  if (!Array.isArray(v) || v.length > AGENT_PROJECTS_MAX) return null;
  const out: string[] = [];
  for (const x of v) {
    if (typeof x !== "string" || x.length < 2 || x.length > 1024 || !x.startsWith("/") || /[\u0000-\u001f\u007f]/.test(x)) return null;
    if (x.split("/").some((part) => part === "..")) return null;
    if (!out.includes(x)) out.push(x);
  }
  return out;
}

// ── Local routes (R) ──

export function parseInviteInput(body: unknown, opts: { sandbox?: boolean }): { address: string; displayName: string; identity?: TailscaleIdentityInput } {
  if (!isObj(body) || !onlyKeys(body, ["address", "displayName", "identity", "tsLogin"])) return fail("body");
  const identity = parseIdentity(body);
  return { address: sanitizeAddress(body.address, opts) ?? fail("address"), displayName: sanitizeDisplayName(body.displayName) ?? fail("displayName"),
    ...(identity ? { identity } : {}) };
}

/** Etap 5: a trust change by the Tailscale identity (optional on `peers/invite`, `peers/confirm`, `peers/confirm-key`):
 *  `identity: "tailscale"` and the login the app's `tailscale whois` gave for that address. Both or neither. */
export interface TailscaleIdentityInput { via: "tailscale"; tsLogin: string }
export function parseIdentity(body: Obj): TailscaleIdentityInput | null {
  if (body.identity === undefined && body.tsLogin === undefined) return null;
  if (body.identity !== "tailscale") return fail("identity");
  return { via: "tailscale", tsLogin: sanitizeLogin(body.tsLogin) ?? fail("tsLogin") };
}

/** `peers/link`: empty, or `{ forLogin }` (a link for one Tailscale account: its pair request is accepted without a
 *  second click here). */
export function parseLinkInput(body: unknown): { forLogin: string | null } {
  if (!isObj(body) || !onlyKeys(body, ["forLogin"])) return fail("body");
  if (body.forLogin === undefined) return { forLogin: null };
  return { forLogin: sanitizeLogin(typeof body.forLogin === "string" ? body.forLogin.trim().toLowerCase() : null) ?? fail("forLogin") };
}

/** `peers/nearby`: addresses of Macs on the same network (at most NEARBY_MAX, each a peer address). */
export function parseNearbyInput(body: unknown, opts: { sandbox?: boolean }, max: number): { addresses: string[] } {
  if (!isObj(body) || !onlyKeys(body, ["addresses"]) || !Array.isArray(body.addresses) || body.addresses.length > max) return fail("addresses");
  const out: string[] = [];
  for (const a of body.addresses) {
    const v = sanitizeAddress(a, opts) ?? fail("addresses");
    if (!out.includes(v)) out.push(v);
  }
  return { addresses: out };
}

/** Logins compared as Tailscale shows them (case does not matter). */
export const sameLogin = (a: string | null | undefined, b: string | null | undefined): boolean =>
  typeof a === "string" && typeof b === "string" && a.length > 0 && a.toLowerCase() === b.toLowerCase();

/** `peers/join`: only the link text. */
export function parseJoinInput(body: unknown): { link: string } {
  if (!isObj(body) || !onlyKeys(body, ["link"]) || typeof body.link !== "string") return fail("body");
  return { link: body.link };
}

export function parsePeerIdInput(body: unknown, extra: readonly string[] = []): { peerId: string } & Obj {
  if (!isObj(body) || !onlyKeys(body, ["peerId", ...extra])) return fail("body");
  if (typeof body.peerId !== "string" || !PEER_ID_RE.test(body.peerId)) return fail("peerId");
  return body as { peerId: string } & Obj;
}

export function parseSettingsInput(body: unknown): Partial<Pick<MpConfig, "acceptRequests" | "reviewAnswers" | "ownControl">> {
  if (!isObj(body) || !onlyKeys(body, ["acceptRequests", "reviewAnswers", "ownControl"])) return fail("body");
  const out: Partial<Pick<MpConfig, "acceptRequests" | "reviewAnswers" | "ownControl">> = {};
  if (body.ownControl !== undefined) out.ownControl = typeof body.ownControl === "boolean" ? body.ownControl : fail("ownControl");
  if (body.acceptRequests !== undefined) out.acceptRequests = typeof body.acceptRequests === "boolean" ? body.acceptRequests : fail("acceptRequests");
  if (body.reviewAnswers !== undefined) out.reviewAnswers = typeof body.reviewAnswers === "boolean" ? body.reviewAnswers : fail("reviewAnswers");
  return out;
}
