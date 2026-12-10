/** Multiplayer, sender side: "what will leave" and sending. `preview` masks the quote and the attachment and returns
 *  exactly the text that would be sent, with a one-time token bound to that content; `send` accepts only that token
 *  and sends the previewed content (a file changed after the preview does not change what leaves). A strong secret
 *  in the quote or the attachment blocks the request with an explanation. */
import { createHash, randomBytes } from "node:crypto";
import { CHAIN_DEPTH_MAX, PREVIEW_TTL_MS, QUOTE_MAX } from "./constants";
import { AttachmentError, diffAttachment, readProjectFile } from "./attachment";
import type { MultiplayerCore, NewOutbound } from "./core";
import type { FlowHost } from "./host";
import { maskForPeer } from "./mask";
import { canonicalHash } from "./request-handler";
import { isObj, PEER_ID_RE, safeText, SchemaError } from "./schema";
import { REQUEST_KINDS, type AttachmentRecord, type OutboundTask, type RequestKind } from "./types";

export class OutboundError extends Error {
  /** `extra`: fields the client needs next to the code (e.g. the masked text to confirm again). */
  constructor(readonly status: number, readonly code: string, readonly extra: Record<string, unknown> = {}) { super(code); }
}

/** The value a client sends back as `confirm` after the person read a masked text again: the hash of that text. */
export const confirmHashOf = (maskedText: string): string => canonicalHash({ masked: maskedText });

export interface OutboundDraft {
  to: string;
  kind: RequestKind;
  quote: string;
  attachment: { path: string; sessionId: string } | { diff: string } | null;
  returnTo: string | null;
  /** `update`: the question asks the other person to update modularOS (a question to the person only). The marker
   *  travels only to a pair that said protocol 2; an older Mac gets the same text as a plain question. */
  note?: "update";
}

export interface ChainInfo { depth: number; chainParent: string; referenceTaskIds: string[]; parentLogin: string | null }

export interface Preview {
  previewToken: string | null;
  exact: { to: string; kind: RequestKind; quote: string; attachment: { filename: string; mediaType: string; bytes: number; sha256: string; text: string } | null };
  masked: { hits: number; strong: number };
  blocked?: "strong-secret";
  explanation?: string;
  contentHash: string;
  /** With masked.hits > 0: what `send` needs as `confirm` (the person read the masked text again); null otherwise. */
  confirm: string | null;
}

interface Pending { exact: Preview["exact"]; attachment: AttachmentRecord | null; returnTo: string | null; returnName: string | null; chain: ChainInfo | null; hash: string; expiresAt: number;
  confirm: string | null; hits: number; sending?: boolean; note?: "update" }

const SID_RE = /^[A-Za-z0-9_-]{8,128}$/;

export function parseDraft(body: unknown, opts: { allowReturnTo: boolean }): OutboundDraft {
  if (!isObj(body)) throw new SchemaError("body");
  const allowed = ["to", "kind", "quote", "attachment", "returnTo", "note"];
  if (Object.keys(body).some((k) => !allowed.includes(k))) throw new SchemaError("body");
  const to = typeof body.to === "string" && PEER_ID_RE.test(body.to) ? body.to : (() => { throw new SchemaError("to"); })();
  const kind = REQUEST_KINDS.includes(body.kind as RequestKind) ? body.kind as RequestKind : (() => { throw new SchemaError("kind"); })();
  const quote = safeText(body.quote, QUOTE_MAX, "quote");
  let attachment: OutboundDraft["attachment"] = null;
  if (body.attachment !== undefined && body.attachment !== null) {
    const a = body.attachment;
    if (!isObj(a)) throw new SchemaError("attachment");
    if (typeof a.diff === "string" && Object.keys(a).length === 1) attachment = { diff: a.diff };
    else if (typeof a.path === "string" && typeof a.sessionId === "string" && SID_RE.test(a.sessionId) && Object.keys(a).length === 2) attachment = { path: a.path, sessionId: a.sessionId };
    else throw new SchemaError("attachment");
  }
  if (kind === "review-attachment" && !attachment) throw new SchemaError("attachment");
  let returnTo: string | null = null;
  if (body.returnTo !== undefined && body.returnTo !== null) {
    if (!opts.allowReturnTo || typeof body.returnTo !== "string" || !SID_RE.test(body.returnTo)) throw new SchemaError("returnTo");
    returnTo = body.returnTo;
  }
  if (body.note !== undefined && body.note !== null && (body.note !== "update" || kind !== "ask-person")) throw new SchemaError("note");
  return { to, kind, quote, attachment, returnTo, ...(body.note === "update" ? { note: "update" as const } : {}) };
}

export class Outbound {
  private readonly pending = new Map<string, Pending>();
  constructor(private readonly core: MultiplayerCore, private readonly host: FlowHost, private readonly now: () => number) {}

  /** Builds the exact outgoing content (masked). `projectOf` resolves the session for a file attachment. */
  async preview(d: OutboundDraft, chain: ChainInfo | null = null, opts: { fromAgentAsk?: boolean } = {}): Promise<Preview> {
    // The beta: a question to the person or a request to their agent, no file, no chain; only an agent's answer may be
    // typed into a waiting session of this Mac (`returnTo`, chosen here by the human, never by an agent). A question
    // an agent of this Mac asked (`fromAgentAsk`, built by AgentAsks with the session the service resolved) carries
    // that session too: the person's answer is pasted there without Enter.
    const returnOk = d.kind === "ask-agent" || (d.kind === "ask-person" && opts.fromAgentAsk === true);
    if (this.core.beta && ((d.kind !== "ask-person" && (d.kind !== "ask-agent" || !this.core.agentRequests)) || d.attachment || chain || (d.returnTo && !returnOk))) {
      throw new OutboundError(409, "not-in-beta");
    }
    const peer = this.core.trust.byId(d.to);
    if (!peer || !peer.key) throw new OutboundError(404, "unknown-peer");
    if (peer.state === "unconfirmed" || peer.untrusted) throw new OutboundError(409, "not-confirmed");
    if (peer.state !== "active" && peer.state !== "paused" && peer.state !== "key-changed") throw new OutboundError(409, "not-paired");
    if (chain && chain.depth > CHAIN_DEPTH_MAX) throw new OutboundError(409, "chain-too-deep");
    const back = d.returnTo ? this.host.sessions().find((s) => s.sid === d.returnTo) : undefined;
    if (d.returnTo && !back) throw new OutboundError(404, "unknown-session");
    let att: AttachmentRecord | null = null;
    try {
      if (d.attachment && "diff" in d.attachment) att = diffAttachment(d.attachment.diff);
      else if (d.attachment) {
        const sid = d.attachment.sessionId;
        const s = this.host.sessions().find((x) => x.sid === sid);
        if (!s) throw new OutboundError(404, "unknown-session");
        att = await readProjectFile(s.cwd, d.attachment.path);
      }
    } catch (e) {
      if (e instanceof AttachmentError) throw new OutboundError(e.code === "too-large" ? 413 : e.code === "not-found" || e.code === "no-project" ? 404 : 422, `attachment-${e.code}`);
      throw e;
    }
    const q = maskForPeer(d.quote);
    const a = att ? maskForPeer(att.text) : null;
    const strong = q.strong + (a?.strong ?? 0);
    const hits = q.hits + (a?.hits ?? 0);
    const maskedAtt: AttachmentRecord | null = att && a ? { ...att, text: a.text, bytes: Buffer.byteLength(a.text, "utf8"), sha256: createHash("sha256").update(a.text, "utf8").digest("hex") } : null;
    const exact: Preview["exact"] = { to: d.to, kind: d.kind, quote: q.text, attachment: maskedAtt };
    const hash = canonicalHash({ exact, returnTo: d.returnTo, chain, ...(d.note ? { note: d.note } : {}) });
    if (strong > 0) {
      return { previewToken: null, exact, masked: { hits, strong }, blocked: "strong-secret", contentHash: hash, confirm: null,
        explanation: "The request contains what looks like a secret (a key, token or password). Remove it and preview again; nothing was sent." };
    }
    const token = `mpv_${randomBytes(18).toString("hex")}`;
    const confirm = hits > 0 ? hash : null;
    this.prune();
    this.pending.set(token, { exact, attachment: maskedAtt, returnTo: d.returnTo, returnName: back?.name.slice(0, 80) ?? null, chain, hash, expiresAt: this.now() + PREVIEW_TTL_MS, confirm, hits,
      ...(d.note ? { note: d.note } : {}) });
    return { previewToken: token, exact, masked: { hits, strong }, contentHash: hash, confirm };
  }

  /** Checks a token and, for a masked text, the second consent (`confirm` = the preview's `confirm`). A refusal keeps the
   *  token, so the person can confirm and send without a new preview. */
  private take(token: unknown, confirm: unknown): Pending {
    if (typeof token !== "string" || !/^mpv_[0-9a-f]{36}$/.test(token)) throw new OutboundError(409, "blocked-or-unknown-preview");
    const p = this.pending.get(token);
    if (!p || this.now() > p.expiresAt) { this.pending.delete(token); throw new OutboundError(409, "preview-expired"); }
    if (p.confirm !== null && confirm !== p.confirm) {
      throw new OutboundError(409, "reconfirm-required", { masked: { text: p.exact.quote, hits: p.hits }, confirm: p.confirm });
    }
    if (p.chain && p.chain.depth > CHAIN_DEPTH_MAX) throw new OutboundError(409, "chain-too-deep");
    if (p.sending) throw new OutboundError(409, "in-progress");
    return p;
  }

  /** Sends exactly the previewed content (in memory, written in the background); the token is spent. */
  send(token: unknown, confirm?: unknown): OutboundTask {
    const p = this.take(token, confirm);
    this.pending.delete(token as string);
    const t = this.core.enqueueOutbound(this.input(p));
    this.core.runner.poke(t.id);
    return t;
  }

  /** The human's send from the app: sealed and written before it is queued; a failed write (PersistError, 503) keeps
   *  the token for a retry and nothing leaves. */
  async sendDurable(token: unknown, confirm?: unknown): Promise<OutboundTask> {
    const p = this.take(token, confirm);
    p.sending = true;
    try {
      const t = await this.core.createOutbound(this.input(p));
      this.pending.delete(token as string);
      this.core.runner.poke(t.id);
      return t;
    } finally { p.sending = false; }
  }

  private input(p: Pending): NewOutbound {
    return { peerId: p.exact.to, kind: p.exact.kind, quote: p.exact.quote, attachment: p.attachment, returnTo: p.returnTo, returnName: p.returnName,
      ...(p.note ? { note: p.note } : {}),
      // Etap 3: how many fragments the mask hid (the thread says "1 item hidden"; never leaves this Mac).
      ...(p.hits > 0 ? { hidden: p.hits } : {}),
      ...(p.chain ? { depth: p.chain.depth, chainParent: p.chain.chainParent, referenceTaskIds: p.chain.referenceTaskIds, parentLogin: p.chain.parentLogin } : {}) };
  }

  private prune(): void {
    const now = this.now();
    for (const [k, v] of this.pending) if (now > v.expiresAt) this.pending.delete(k);
  }
}
