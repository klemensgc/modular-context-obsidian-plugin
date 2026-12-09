/** Multiplayer: chained requests. While working on a request, the recipient's agent (or the person) may propose a
 *  request to a further person. A proposal only records the previewed content; nothing leaves until the person of
 *  this Mac approves it (a human-only route). Depth = parent depth + 1, hard limit 3 (loop protection). An agent may
 *  propose only for the request its own session is working on. Proposals live in memory (lost on restart). */
import { randomBytes } from "node:crypto";
import { CHAIN_DEPTH_MAX } from "./constants";
import type { MultiplayerCore } from "./core";
import { OutboundError, parseDraft, type Outbound, type Preview } from "./outbound";
import { isObj, SchemaError } from "./schema";
import type { OutboundTask } from "./types";

export interface Proposal {
  id: string;
  parentTaskId: string;
  proposedBy: "agent" | "human";
  createdAt: number;
  depth: number;
  preview: Preview;
  state: "pending-human" | "approved" | "declined";
  outboundId: string | null;
}

const ACTIVE_PARENT = new Set(["allowed", "working", "answer-ready", "answering", "received"]);

export class Chains {
  private readonly proposals = new Map<string, Proposal>();
  constructor(private readonly core: MultiplayerCore, private readonly outbound: Outbound, private readonly now: () => number) {}

  async propose(body: unknown, caller: { kind: "agent" | "human"; agentSid: string | null }): Promise<Proposal> {
    if (!isObj(body) || typeof body.parentTaskId !== "string") throw new SchemaError("parentTaskId");
    const { parentTaskId, ...rest } = body;
    const parent = this.core.store.getInbound(parentTaskId);
    if (!parent) throw new OutboundError(404, "unknown-task");
    if (!ACTIVE_PARENT.has(parent.state)) throw new OutboundError(409, "parent-finished");
    if (caller.kind === "agent" && (!caller.agentSid || caller.agentSid !== parent.agentSid)) throw new OutboundError(403, "not-your-task");
    const depth = parent.depth + 1;
    if (depth > CHAIN_DEPTH_MAX) throw new OutboundError(409, "chain-too-deep");
    // An agent's proposal never names a session for the answer: it comes back as a card to the person.
    const draft = parseDraft(rest, { allowReturnTo: caller.kind === "human" });
    // Stage 1c (confused deputy): a chain never goes to another Mac of this login — whoever asked us cannot reach
    // our own Macs through our agent, not even as an ordinary request.
    if (this.isOwnMac(draft.to)) throw new OutboundError(409, "own-mac");
    if (draft.attachment && "path" in draft.attachment && caller.kind === "agent" && draft.attachment.sessionId !== parent.agentSid) {
      throw new OutboundError(403, "not-your-session");
    }
    const preview = await this.outbound.preview(draft, { depth, chainParent: parent.id, referenceTaskIds: [parent.id], parentLogin: parent.owner });
    const p: Proposal = { id: `mpp_${randomBytes(12).toString("hex")}`, parentTaskId, proposedBy: caller.kind, createdAt: this.now(), depth, preview,
      state: "pending-human", outboundId: null };
    this.proposals.set(p.id, p);
    void this.core.journal.append({ ev: "chain.proposed", side: "out", taskId: parent.id, kind: draft.kind,
      content: { quote: preview.exact.quote, ...(preview.exact.attachment ? { attachment: preview.exact.attachment.text } : {}) } });
    return p;
  }

  private isOwnMac(peerId: string): boolean {
    const self = this.core.selfLogin;
    const p = this.core.trust.byId(peerId);
    return !!self && !!p && p.login === self;
  }

  list(): Proposal[] { return [...this.proposals.values()]; }
  get(id: string): Proposal | null { return this.proposals.get(id) ?? null; }

  /** The person approves a proposal: the request is sealed and written before it is queued (PersistError otherwise:
   *  503, the proposal stays pending and the approval can be repeated). */
  async approve(id: string): Promise<OutboundTask> {
    const p = this.proposals.get(id);
    if (!p) throw new OutboundError(404, "unknown-proposal");
    if (p.state !== "pending-human") throw new OutboundError(409, "bad-state");
    if (p.preview.blocked || !p.preview.previewToken) throw new OutboundError(409, "strong-secret");
    if (this.isOwnMac(p.preview.exact.to)) throw new OutboundError(409, "own-mac");
    const t = await this.outbound.sendDurable(p.preview.previewToken);
    p.state = "approved";
    p.outboundId = t.id;
    return t;
  }

  decline(id: string): void {
    const p = this.proposals.get(id);
    if (!p) throw new OutboundError(404, "unknown-proposal");
    if (p.state !== "pending-human") throw new OutboundError(409, "bad-state");
    p.state = "declined";
  }
}
