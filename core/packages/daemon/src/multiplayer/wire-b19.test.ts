/** Wire compatibility with build 19 (the released 1.1.0-beta.7), receiving side: a question to a person, a request to
 *  the agent and a pair request with an invite link, as this service sends them, must pass the readers build 19 runs at
 *  its entrance. The readers below are frozen copies of `schema.ts` at that build (`parseSendMessage`, `parsePairBody`
 *  and the helpers they call, verbatim but for names; the limits are copied as numbers, so a later change of a
 *  constant here does not move them). The bodies are taken at the moment the sender's client sends them (Nora's
 *  `PeerClient.send` and Sam's `PeerClient.pair`), after a JSON round trip, the way they travel. */
import test from "node:test";
import assert from "node:assert/strict";
import { sanitizeJwkP256, type JwkP256 } from "../remote/state-schema";
import { delivered, pairNodes } from "./testing/flow-rig";
import { localApi, peerAt, startPeopleRig } from "./testing/people";
import { sha256hex } from "./signature";
import { buildSendBody } from "./outbox-runner";
import { EXT_MP as EXT_MP_NOW } from "./constants";
import type { OutboundTask } from "./types";

// ── Frozen at build 19 (schema.ts, constants.ts, types.ts) ──

const B19 = {
  EXT_MP: "urn:modularos:a2a:ext:multiplayer:v1",
  EXT_SIG: "urn:modularos:a2a:ext:request-signature:v1",
  EXT_OWN: "urn:modularos:a2a:ext:own-control:v1",
  QUOTE_MAX: 4000,
  OWN_TEXT_MAX: 4000,
  ATTACHMENT_MAX: 256 * 1024,
  DISPLAY_NAME_MAX: 60,
  LOGIN_MAX: 128,
  FILENAME_MAX: 128,
  ID_MAX: 64,
  ADDRESS_MAX: 300,
  CHAIN_DEPTH_MAX: 3,
  ATTACHMENT_MEDIA_TYPES: new Set([
    "text/plain", "text/markdown", "text/x-diff", "text/x-patch", "text/csv", "application/json", "text/x-typescript",
    "text/javascript", "text/x-python", "text/x-swift", "text/html", "text/css", "application/yaml", "text/yaml", "application/toml",
  ]),
  REQUEST_KINDS: ["ask-person", "ask-agent", "review-attachment"] as const,
};

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const onlyKeys = (o: Obj, keys: readonly string[]): boolean => Object.keys(o).every((k) => keys.includes(k));
class SchemaErrorB19 extends Error { constructor(readonly field: string) { super(`invalid field: ${field}`); } }
const fail = (field: string): never => { throw new SchemaErrorB19(field); };

const UNSAFE_CHARS = "\\u0000-\\u0008\\u000b-\\u001f\\u007f-\\u009f\\u061c\\u200b-\\u200f\\u2028-\\u202e\\u2060-\\u2069\\ufeff\\u{e0000}-\\u{e007f}";
const UNSAFE_MULTI = new RegExp(`[${UNSAFE_CHARS}]`, "u");
const UNSAFE_LINE = new RegExp(`[\\n\\t${UNSAFE_CHARS}]`, "u");

function safeText(v: unknown, max: number, field: string, opts: { allowEmpty?: boolean; singleLine?: boolean } = {}): string {
  if (typeof v !== "string") return fail(field);
  if (!opts.allowEmpty && v.length === 0) return fail(field);
  if (v.length > max) return fail(field);
  if (v.normalize("NFC") !== v) return fail(field);
  if ((opts.singleLine ? UNSAFE_LINE : UNSAFE_MULTI).test(v)) return fail(field);
  return v;
}

const ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const INVITE_ID_RE = /^[A-Za-z0-9_-]{22}$/;
const LOGIN_RE = /^[A-Za-z0-9._%+@:-]{1,128}$/;

function sanitizeLogin(v: unknown): string | null {
  if (typeof v !== "string" || v.length === 0 || v.length > B19.LOGIN_MAX || !LOGIN_RE.test(v)) return null;
  return v;
}

function sanitizeAddress(v: unknown, opts: { sandbox?: boolean } = {}): string | null {
  if (typeof v !== "string" || v.length > B19.ADDRESS_MAX) return null;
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

function sanitizeDisplayName(v: unknown): string | null {
  try { return safeText(v, B19.DISPLAY_NAME_MAX, "displayName", { singleLine: true }).trim() || null; } catch { return null; }
}

interface MetaB19 { kind: string; senderTaskId: string; ttlSeconds: number; returnContext: { hasReturnTo: boolean };
  chain: { depth: number; parentLogin: string | null } | null; sentAt: number; own: { sid: string } | null; probe: boolean }
interface AttachmentB19 { filename: string; mediaType: string; bytes: number; sha256: string; text: string }
interface SendB19 { messageId: string; quote: string; attachment: AttachmentB19 | null; referenceTaskIds: string[]; meta: MetaB19 }

function decodeUtf8Strict(buf: Buffer): string | null {
  try { return new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch { return null; }
}

function attachmentFromPart(p: Obj): AttachmentB19 {
  if (!onlyKeys(p, ["text", "raw", "filename", "mediaType", "metadata"]) || p.metadata !== undefined) return fail("parts[1]");
  const mediaType = typeof p.mediaType === "string" ? p.mediaType : fail("parts[1].mediaType");
  if (!B19.ATTACHMENT_MEDIA_TYPES.has(mediaType)) return fail("parts[1].mediaType");
  let text: string;
  let filename: string;
  if (typeof p.raw === "string" && p.text === undefined) {
    if (!/^[A-Za-z0-9+/]*={0,2}$/.test(p.raw) || p.raw.length > Math.ceil(B19.ATTACHMENT_MAX / 3) * 4) return fail("parts[1].raw");
    const buf = Buffer.from(p.raw, "base64");
    if (buf.length > B19.ATTACHMENT_MAX || buf.length === 0) return fail("parts[1].raw");
    const t = decodeUtf8Strict(buf);
    if (t === null || t.includes("\u0000")) return fail("parts[1].raw");
    text = t;
    filename = typeof p.filename === "string" && p.filename.length >= 1 && p.filename.length <= B19.FILENAME_MAX && !/[/\\\u0000]/.test(p.filename)
      && p.filename !== "." && p.filename !== ".." ? p.filename : fail("parts[1].filename");
    safeText(filename, B19.FILENAME_MAX, "parts[1].filename", { singleLine: true });
  } else if (typeof p.text === "string" && p.raw === undefined && mediaType === "text/x-diff") {
    if (Buffer.byteLength(p.text, "utf8") > B19.ATTACHMENT_MAX || p.text.length === 0 || p.text.includes("\u0000")) return fail("parts[1].text");
    text = p.text;
    filename = p.filename === undefined || p.filename === "" ? "changes.diff"
      : (typeof p.filename === "string" && p.filename.length <= B19.FILENAME_MAX && !/[/\\\u0000]/.test(p.filename) ? p.filename : fail("parts[1].filename"));
  } else return fail("parts[1]");
  if (/[‪-‮⁦-⁩]/.test(text)) return fail("parts[1].bidi");
  return { filename, mediaType, bytes: Buffer.byteLength(text, "utf8"), sha256: sha256hex(text), text };
}

const OWN_SID_RE = /^[A-Za-z0-9_-]{8,128}$/;

function parseMeta(v: unknown, ownExt: boolean): MetaB19 {
  if (!isObj(v) || !onlyKeys(v, ["kind", "senderTaskId", "ttlSeconds", "returnContext", "chain", "sentAt", "own", "probe"])) return fail("metadata");
  const kind = ownExt ? (v.kind === "own-prompt" ? "own-prompt" : fail("metadata.kind"))
    : (B19.REQUEST_KINDS as readonly unknown[]).includes(v.kind) ? v.kind as string : fail("metadata.kind");
  let own: MetaB19["own"] = null;
  if (kind === "own-prompt") {
    const o = v.own;
    if (!isObj(o) || !onlyKeys(o, ["sid"]) || typeof o.sid !== "string" || !OWN_SID_RE.test(o.sid)) return fail("metadata.own");
    own = { sid: o.sid };
  } else if (v.own !== undefined) return fail("metadata.own");
  const senderTaskId = typeof v.senderTaskId === "string" && ID_RE.test(v.senderTaskId) ? v.senderTaskId : fail("metadata.senderTaskId");
  const ttlSeconds = typeof v.ttlSeconds === "number" && Number.isSafeInteger(v.ttlSeconds) && v.ttlSeconds > 0 && v.ttlSeconds <= 86400 ? v.ttlSeconds : fail("metadata.ttlSeconds");
  const rc = v.returnContext;
  if (!isObj(rc) || !onlyKeys(rc, ["hasReturnTo"]) || typeof rc.hasReturnTo !== "boolean") return fail("metadata.returnContext");
  let chain: MetaB19["chain"] = null;
  if (v.chain !== undefined && v.chain !== null) {
    const c = v.chain;
    if (!isObj(c) || !onlyKeys(c, ["depth", "parentLogin"])) return fail("metadata.chain");
    const depth = typeof c.depth === "number" && Number.isSafeInteger(c.depth) && c.depth >= 1 && c.depth <= B19.CHAIN_DEPTH_MAX ? c.depth : fail("metadata.chain.depth");
    const parentLogin = c.parentLogin === undefined || c.parentLogin === null ? null : (sanitizeLogin(c.parentLogin) ?? fail("metadata.chain.parentLogin"));
    chain = { depth, parentLogin };
  }
  const sentAt = typeof v.sentAt === "number" && Number.isSafeInteger(v.sentAt) && v.sentAt > 0 ? v.sentAt : fail("metadata.sentAt");
  if (kind === "own-prompt" && chain !== null) return fail("metadata.chain");
  if (v.probe !== undefined && v.probe !== true) return fail("metadata.probe");
  return { kind, senderTaskId, ttlSeconds, returnContext: { hasReturnTo: rc.hasReturnTo }, chain, sentAt, own, probe: v.probe === true };
}

function parseSendMessageB19(body: unknown): SendB19 {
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
  if (!Array.isArray(ext) || !ext.includes(B19.EXT_MP) || !ext.includes(B19.EXT_SIG) || new Set(ext).size !== ext.length
    || !(ext.length === 2 || (ext.length === 3 && ext.includes(B19.EXT_OWN)))) return fail("message.extensions");
  const ownExt = ext.length === 3;
  let referenceTaskIds: string[] = [];
  if (m.referenceTaskIds !== undefined) {
    const r = m.referenceTaskIds;
    if (!Array.isArray(r) || r.length > 1 || r.some((x) => typeof x !== "string" || x.length > B19.ID_MAX || !ID_RE.test(x))) return fail("message.referenceTaskIds");
    referenceTaskIds = r as string[];
  }
  const parts = m.parts;
  if (!Array.isArray(parts) || parts.length < 1 || parts.length > 2) return fail("message.parts");
  const p0 = parts[0];
  if (!isObj(p0) || !onlyKeys(p0, ["text", "mediaType"]) || (p0.mediaType !== undefined && p0.mediaType !== "text/plain")) return fail("parts[0]");
  const quote = safeText(p0.text, ownExt ? B19.OWN_TEXT_MAX : B19.QUOTE_MAX, "parts[0].text");
  const attachment = parts.length === 2 ? (isObj(parts[1]) ? attachmentFromPart(parts[1]) : fail("parts[1]")) : null;
  const md = m.metadata;
  if (!isObj(md) || !onlyKeys(md, [B19.EXT_MP]) || !(B19.EXT_MP in md)) return fail("message.metadata");
  const meta = parseMeta(md[B19.EXT_MP], ownExt);
  if (meta.kind === "own-prompt" && (attachment || referenceTaskIds.length)) return fail("own");
  if (meta.kind === "review-attachment" && !attachment) return fail("attachment-required");
  if ((meta.chain !== null) !== (referenceTaskIds.length === 1)) return fail("chain");
  return { messageId, quote, attachment, referenceTaskIds, meta };
}

interface PairB19 { displayName: string; address: string; key: JwkP256; invite: string; version: string | null; link?: string }
const LINK_SECRET_RE = /^[A-Za-z0-9_-]{43}$/;
const VERSION_RE = /^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$/;
function sanitizeVersion(v: unknown): string | null {
  return typeof v === "string" && VERSION_RE.test(v) ? v : null;
}

function parsePairBodyB19(body: unknown, opts: { sandbox?: boolean; link?: boolean } = {}): PairB19 {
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

// ── Tests ──

/** The bodies a node's client sends (copied through JSON text, as on the wire). */
function capture(node: { core: { client: unknown } }): { sends: unknown[]; pairs: unknown[] } {
  const out = { sends: [] as unknown[], pairs: [] as unknown[] };
  const c = node.core.client as { send: (...a: unknown[]) => Promise<unknown>; pair: (...a: unknown[]) => Promise<unknown> };
  const send = c.send.bind(c), pair = c.pair.bind(c);
  c.send = (address, key, body, opts) => { out.sends.push(JSON.parse(JSON.stringify(body))); return send(address, key, body, opts); };
  c.pair = (address, body) => { out.pairs.push(JSON.parse(JSON.stringify(body))); return pair(address, body); };
  return out;
}

test("build 19 reads a question to a person and a request to the agent exactly as this service sends them", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  try {
    await pairNodes(r, n, s);
    const wire = capture(n);
    const peerId = peerAt(n, s).peerId;
    const quotes: Array<[string, "ask-person" | "ask-agent"]> = [["Lunch at one? Café.", "ask-person"], ["Which port does the API use?", "ask-agent"]];
    for (const [quote, kind] of quotes) {
      const o = await n.core.createOutbound({ peerId, kind, quote, attachment: null, returnTo: null });
      await delivered(n, o.id);
    }
    const asks = wire.sends.filter((b) => (b as { message?: { metadata?: Obj } }).message?.metadata);
    assert.equal(asks.length, 2, "both left through the client");
    for (const [i, [quote, kind]] of quotes.entries()) {
      const read = parseSendMessageB19(asks[i]);
      assert.deepEqual([read.quote, read.meta.kind, read.attachment, read.referenceTaskIds, read.meta.chain, read.meta.own, read.meta.probe],
        [quote, kind, null, [], null, null, false]);
      assert.equal(read.meta.returnContext.hasReturnTo, false);
    }
    // And the receiving service of today took both (same parser shape): two open rows at Sam's.
    assert.equal(s.core.store.listInbound().length, 2);
  } finally { await r.close(); }
});

test("build 19 reads a pair request that carries an invite link (Sam joins with Nora's link)", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const wire = capture(b);
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const joined = await apiB.call("POST", "peers/join", { link });
    assert.equal(joined.status, 200, JSON.stringify(joined.json));
    assert.equal(wire.pairs.length, 1);
    const read = parsePairBodyB19(wire.pairs[0], { sandbox: true, link: true });
    assert.equal(read.address, b.address);
    assert.ok(read.link && LINK_SECRET_RE.test(read.link), "the secret travels in the one field build 19 knows");
    assert.deepEqual(read.key, b.core.signer.publicJwk());
    assert.equal(peerAt(a, b).state, "invited-in");
    assert.equal(peerAt(a, b).viaLink, true);
    // Without the link field (an ordinary invite) build 19 refuses `link`, as before: the shape is the same as then.
    assert.throws(() => parsePairBodyB19(wire.pairs[0], { sandbox: true, link: false }), (e: unknown) => e instanceof SchemaErrorB19 && e.field === "pair");
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("protocol 2: a request to a pair that never said its protocol has the metadata keys of build 19 exactly; the update marker goes only to protocol 2", () => {
  const t = { id: "mpo_1", messageId: "mpm_1", peerId: "peer_0000000000000001", kind: "ask-person", quote: "Please update modularOS.", attachment: null,
    returnTo: null, depth: 0, referenceTaskIds: [], note: "update" } as unknown as OutboundTask;
  const keysOf = (b: unknown) => Object.keys(((b as { message: { metadata: Obj } }).message.metadata[EXT_MP_NOW]) as Obj);
  for (const peerProtocol of [undefined, null, 1]) {
    const body = buildSendBody(t, 1_800_000_000_000, { peerProtocol });
    assert.deepEqual(keysOf(body), ["kind", "senderTaskId", "ttlSeconds", "returnContext", "sentAt"], String(peerProtocol));
    assert.equal(parseSendMessageB19(JSON.parse(JSON.stringify(body))).meta.kind, "ask-person", "build 19 takes it");
  }
  assert.deepEqual(keysOf(buildSendBody(t, 1, { probe: true })), ["kind", "senderTaskId", "ttlSeconds", "returnContext", "sentAt", "probe"]);
  const two = buildSendBody(t, 1_800_000_000_000, { peerProtocol: 2 });
  assert.deepEqual(keysOf(two), ["kind", "senderTaskId", "ttlSeconds", "returnContext", "sentAt", "note"]);
  // Build 19's strict reader would refuse that body: which is why it only goes to a pair that said protocol 2.
  assert.throws(() => parseSendMessageB19(JSON.parse(JSON.stringify(two))), (e: unknown) => e instanceof SchemaErrorB19 && e.field === "metadata");
  // Any other kind never carries it.
  assert.equal(keysOf(buildSendBody({ ...t, kind: "ask-agent" } as OutboundTask, 1, { peerProtocol: 2 })).includes("note"), false);
});
