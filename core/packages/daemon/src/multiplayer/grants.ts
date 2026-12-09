/** Multiplayer: one-time consent grants for InputService callers `peer` and `peer-answer`.
 *
 *  A grant is the only key that lets text from the Multiplayer flow into a terminal. It is bound to the caller, the
 *  session id, the SHA-256 of the exact text and a task id, lives 10 minutes and is spent on first use (also on a
 *  refused send; the flow mints a new one for the next attempt only while the approval still stands). Grants are
 *  minted only by the flow (approval of an inbound request, answer to a request the person sent). */
import { createHash, randomBytes } from "node:crypto";
import type { PeerGrantVerifier } from "../input-service";
import { GRANT_TTL_MS } from "./constants";

/** `own` (stage 1c): a prompt from another Mac of the same person with the role `own`. */
export type MpCaller = "peer" | "peer-answer" | "own";

interface Grant { caller: MpCaller; sid: string; textHash: string; taskId: string; expiresAt: number }

const hashText = (t: string): string => createHash("sha256").update(t, "utf8").digest("hex");

export class GrantBook implements PeerGrantVerifier {
  private readonly grants = new Map<string, Grant>();
  constructor(private readonly now: () => number = Date.now) {}

  /** Package-internal: the approval and answer-delivery code paths call this right before a send. */
  issue(caller: MpCaller, sid: string, text: string, taskId: string): string {
    this.prune();
    const id = `mpg_${randomBytes(16).toString("hex")}`;
    this.grants.set(id, { caller, sid, textHash: hashText(text), taskId, expiresAt: this.now() + GRANT_TTL_MS });
    return id;
  }

  consume(grantId: string, caller: MpCaller, sid: string, text: string): boolean {
    const g = this.grants.get(grantId);
    if (!g) return false;
    this.grants.delete(grantId);
    return g.caller === caller && g.sid === sid && g.textHash === hashText(text) && this.now() <= g.expiresAt;
  }

  /** Drops every grant of a task (decline, cancel, failure). */
  revokeTask(taskId: string): void {
    for (const [k, g] of this.grants) if (g.taskId === taskId) this.grants.delete(k);
  }

  get size(): number { return this.grants.size; }

  private prune(): void {
    const now = this.now();
    for (const [k, g] of this.grants) if (now > g.expiresAt) this.grants.delete(k);
  }
}
