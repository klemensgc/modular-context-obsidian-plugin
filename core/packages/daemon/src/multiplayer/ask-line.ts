/** Etap 4, `/ask` from the terminal: where a question stands, as one code from a closed list, and the line the
 *  `modularos ask` command prints for it.
 *
 *  The service computes the code (`askStage`, from the outgoing task as the sender's Mac knows it, never from text) and
 *  sends only the code, the minutes and the name; the sentence is the command's (`askLine`). Both are pure functions,
 *  so the order of lines and the "Working N min" minutes are tested without a service.
 *
 *  Main path: `Sent → Delivered → Sam’s agent started → Working N min → Answered`. Side lines say why it waits (the
 *  other Mac asleep, its app closed, the pair to reconnect, an update needed) or what the other side does (waits for
 *  Sam to allow, the agent passed it to Sam, the agent checks with Sam), and how it ended. */
import type { OutboundTask } from "./types";

export type AskStage =
  | "needs-send" | "sent" | "delivered" | "by-hand" | "allow" | "started" | "working" | "passed" | "checking" | "answered"
  | "offline" | "closed" | "repair" | "update" | "declined" | "expired" | "failed" | "canceled" | "not-sent";

export const ASK_STAGES: readonly AskStage[] = Object.freeze(["needs-send", "sent", "delivered", "by-hand", "allow", "started", "working",
  "passed", "checking", "answered", "offline", "closed", "repair", "update", "declined", "expired", "failed", "canceled", "not-sent"]);

/** Stages after which nothing changes any more. */
export const ASK_FINAL: ReadonlySet<AskStage> = new Set<AskStage>(["answered", "declined", "expired", "failed", "canceled", "not-sent"]);

export interface AskPosition { stage: AskStage; /** Whole minutes of work (only `working`). */ minutes?: number }

const MIN = 60_000;

/** Where an outgoing question stands. `byHand`: the other Mac answers without an agent (protocol 1, no Superagent):
 *  "Delivered" then says the person answers by hand. */
export function askStage(t: Pick<OutboundTask, "state" | "lastTry" | "heldReason" | "remoteAgent" | "statusAt" | "executorKind">, now: number,
  o: { byHand?: boolean } = {}): AskPosition {
  switch (t.state) {
    case "queued": case "waiting-for-peer": case "held": {
      const why = t.lastTry?.why ?? null;
      if (t.state === "held" && t.heldReason === "update-needed") return { stage: "update" };
      if (t.state === "held" && t.heldReason === "not-paired") return { stage: "repair" };
      if (why === "offline" || why === "closed" || why === "repair" || why === "update") return { stage: why };
      return { stage: "sent" };
    }
    case "delivered": return { stage: o.byHand ? "by-hand" : "delivered" };
    case "seen": return { stage: o.byHand ? "by-hand" : "allow" };
    case "allowed": {
      const a = t.remoteAgent;
      if (!a) return { stage: "started" };
      if (a.stage === "needs-person") return { stage: "passed" };
      if (a.stage === "asks-owner") return { stage: "checking" };
      if (a.stage === "working") return { stage: "working", minutes: minutes(now, a.since) };
      return { stage: "started" };
    }
    case "working": return { stage: "working", minutes: minutes(now, t.statusAt?.working ?? null) };
    case "answered": return { stage: "answered" };
    case "declined": return { stage: "declined" };
    case "expired": return { stage: "expired" };
    case "failed": return { stage: "failed" };
    case "canceling": case "canceled": return { stage: "canceled" };
  }
}

function minutes(now: number, since: number | null | undefined): number {
  if (typeof since !== "number" || !Number.isFinite(since)) return 0;
  return Math.max(0, Math.floor((now - since) / MIN));
}

/** A name another person chose, as it may reach a terminal: letters, digits, space and `-'.` only, at most 32
 *  characters; anything else is dropped. Empty = "them". */
export function safeAskName(raw: unknown): string {
  if (typeof raw !== "string") return "";
  return raw.normalize("NFC").replace(/[^\p{L}\p{N} '.-]/gu, "").replace(/\s+/g, " ").trim().slice(0, 32).trim();
}

/** The line for a stage. `name` goes through `safeAskName` again (the command never trusts the service). */
export function askLine(p: AskPosition, rawName: string): string {
  const n = safeAskName(rawName);
  const who = n ? `${n}’s` : "their";
  const person = n || "them";
  switch (p.stage) {
    case "needs-send": return "Waiting for you · click Send in modularOS";
    case "sent": return "Sent";
    case "delivered": return "Delivered";
    case "by-hand": return `Delivered · ${n || "they"} answer${n ? "s" : ""} by hand`;
    case "allow": return `Waiting for ${person} to allow`;
    case "started": return `${n ? `${n}’s` : "Their"} agent started`;
    case "working": return p.minutes && p.minutes > 0 ? `Working ${p.minutes} min` : "Working";
    case "passed": return `${n ? `${n}’s` : "Their"} agent passed it to ${person}`;
    case "checking": return `${n ? `${n}’s` : "Their"} agent is checking with ${person}`;
    case "answered": return "Answered";
    case "offline": return `Waiting for ${who} Mac · asleep or offline`;
    case "closed": return `Waiting for ${who} Mac · app closed`;
    case "repair": return `Waiting for ${who} Mac · needs reconnect`;
    case "update": return `Waiting for ${who} Mac · update needed`;
    case "declined": return "Declined";
    case "expired": return "Expired";
    case "failed": return "Failed";
    case "canceled": return "Canceled";
    case "not-sent": return "Not sent";
  }
}
