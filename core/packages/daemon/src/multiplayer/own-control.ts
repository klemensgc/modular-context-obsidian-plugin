/** Multiplayer stage 1c ("Your Macs"), controlling side: prompts to agents on another Mac of the same person.
 *
 *  The role `own` lives on the TARGET Mac (given there by a human, see `peers/own`); this side only lists the Macs of
 *  its own login, asks for their agents (names and states, no content), previews and sends one prompt, and can ask
 *  the target to drop the role. Every entry point is a human-only local route (`own-routes.ts`); `send` turns a
 *  preview token into an own-prompt only with a one-time `HumanApproval("own-send")` minted from that human request,
 *  so no agent, chain or remote request can make one (confused deputy). Status, cancel and the live view of a sent
 *  prompt use the ordinary `outbox/*` routes. */
import { randomBytes } from "node:crypto";
import { OWN_TEXT_MAX, PREVIEW_TTL_MS } from "./constants";
import type { MultiplayerCore } from "./core";
import { maskForPeer } from "./mask";
import { confirmHashOf, OutboundError } from "./outbound";
import { isObj, PEER_ID_RE, safeText, SchemaError } from "./schema";
import { keyWords } from "./signer";
import type { HumanApproval } from "./trust-store";
import type { OutboundTask, PeerRecord } from "./types";

const SID_RE = /^[A-Za-z0-9_-]{8,128}$/;

export interface OwnPreview {
  previewToken: string | null;
  exact: { to: string; sid: string; text: string };
  masked: { hits: number; strong: number };
  blocked?: "strong-secret";
  explanation?: string;
  /** With masked.hits > 0: what `own/send` needs as `confirm` after the person read the masked text again; else null. */
  confirm: string | null;
}

interface Pending { to: string; sid: string; text: string; expiresAt: number; confirm: string | null; hits: number; sending?: boolean }

export class OwnControl {
  private readonly pending = new Map<string, Pending>();
  constructor(private readonly core: MultiplayerCore, private readonly now: () => number) {}

  /** Macs of this login (pairs whose login equals the frame's `selfLogin`). */
  macs(): object[] {
    const self = this.core.selfLogin;
    if (!self) return [];
    return this.core.trust.list().filter((p) => p.login === self).map((p) => ({
      peerId: p.peerId, displayName: p.displayName, address: p.address, state: p.state, keyId: p.keyId, words: p.key ? keyWords(p.key) : null,
      /** The role of THAT Mac on this one (whether this Mac takes prompts from it). Its role for us lives over there. */
      roleHere: p.role ?? "person",
    }));
  }

  /** A pair of this login that can be addressed (active, pinned key). */
  private target(peerId: string): PeerRecord {
    const self = this.core.selfLogin;
    if (!self) throw new OutboundError(409, "no-self-login");
    const p = this.core.trust.byId(peerId);
    if (!p || !p.key) throw new OutboundError(404, "unknown-peer");
    if (p.login !== self) throw new OutboundError(409, "not-own-mac");
    if (p.state !== "active") throw new OutboundError(409, "not-active");
    return p;
  }

  async agents(peerId: string): Promise<unknown[]> {
    const p = this.target(peerId);
    const r = await this.core.client.ownAgents(p.address, p.key!);
    if (r.kind === "ok") {
      const rows = (r.json as { agents?: unknown } | null)?.agents;
      return Array.isArray(rows) ? rows.slice(0, 64).map(cleanRow).filter((x) => x !== null) : [];
    }
    if (r.kind === "error") throw new OutboundError(403, String((r.json as { error?: unknown } | null)?.error ?? "refused").slice(0, 40));
    throw new OutboundError(502, "unreachable");
  }

  preview(body: unknown): OwnPreview {
    if (!isObj(body) || Object.keys(body).some((k) => !["to", "sid", "text"].includes(k))) throw new SchemaError("body");
    const to = typeof body.to === "string" && PEER_ID_RE.test(body.to) ? body.to : (() => { throw new SchemaError("to"); })();
    const sid = typeof body.sid === "string" && SID_RE.test(body.sid) ? body.sid : (() => { throw new SchemaError("sid"); })();
    const text = safeText(body.text, OWN_TEXT_MAX, "text");
    this.target(to);
    // The text goes to the owner's own agent, yet it also lands in both journals and on the wire: a strong secret blocks.
    const m = maskForPeer(text);
    const exact = { to, sid, text: m.text };
    if (m.strong > 0) {
      return { previewToken: null, exact, masked: { hits: m.hits, strong: m.strong }, blocked: "strong-secret", confirm: null,
        explanation: "The prompt contains what looks like a secret (a key, token or password). Remove it and preview again; nothing was sent." };
    }
    this.prune();
    const token = `mpw_${randomBytes(18).toString("hex")}`;
    const confirm = m.hits > 0 ? confirmHashOf(m.text) : null;
    this.pending.set(token, { ...exact, expiresAt: this.now() + PREVIEW_TTL_MS, confirm, hits: m.hits });
    return { previewToken: token, exact, masked: { hits: m.hits, strong: 0 }, confirm };
  }

  /** The pair a token is for (the route mints the approval for exactly that pair). */
  peerOfToken(token: unknown): string {
    if (typeof token !== "string" || !/^mpw_[0-9a-f]{36}$/.test(token)) throw new OutboundError(409, "blocked-or-unknown-preview");
    const p = this.pending.get(token);
    if (!p || this.now() > p.expiresAt) throw new OutboundError(409, "preview-expired");
    return p.to;
  }

  /** A masked prompt leaves only with `confirm` = the preview's `confirm` (the person read it again); a refusal, and a
   *  failed write (PersistError, 503), keep the token. The prompt is sealed and written before it is queued. */
  async send(token: string, approval: HumanApproval | null, confirm?: unknown): Promise<OutboundTask> {
    const p = this.pending.get(token);
    if (!p || this.now() > p.expiresAt) { this.pending.delete(token); throw new OutboundError(409, "preview-expired"); }
    if (p.confirm !== null && confirm !== p.confirm) {
      throw new OutboundError(409, "reconfirm-required", { masked: { text: p.text, hits: p.hits }, confirm: p.confirm });
    }
    if (p.sending) throw new OutboundError(409, "in-progress");
    this.target(p.to);
    p.sending = true;
    try {
      const t = await this.core.createOutbound({ peerId: p.to, kind: "own-prompt", quote: p.text, attachment: null, returnTo: null, ownSid: p.sid }, approval);
      this.pending.delete(token);
      this.core.runner.poke(t.id);
      return t;
    } finally { p.sending = false; }
  }

  async revoke(peerId: string): Promise<boolean> {
    const p = this.core.trust.byId(peerId);
    if (!p || !p.key) throw new OutboundError(404, "unknown-peer");
    const r = await this.core.client.ownRevoke(p.address, p.key);
    void this.core.journal.append({ ev: "out.own.revoke", side: "out", peer: { login: p.login, displayName: p.displayName }, content: { reason: r.kind } });
    if (r.kind === "ok") return true;
    throw new OutboundError(502, "unreachable");
  }

  private prune(): void {
    const now = this.now();
    for (const [k, v] of this.pending) if (now > v.expiresAt) this.pending.delete(k);
  }
}

/** A row from the other Mac, field by field (it is our own Mac, but its answer is still network input). */
function cleanRow(v: unknown): object | null {
  if (!isObj(v) || typeof v.sid !== "string" || !SID_RE.test(v.sid)) return null;
  const str = (x: unknown, max: number) => (typeof x === "string" ? x.slice(0, max).replace(/[\u0000-\u001f\u007f-\u009f‪-‮⁦-⁩]/g, "") : null);
  return { sid: v.sid, name: str(v.name, 80) ?? "", project: str(v.project, 80), agent: v.agent === "codex" ? "codex" : "claude",
    state: v.state === "idle" ? "idle" : "working", pending: v.pending === true, canTake: v.canTake === true };
}
