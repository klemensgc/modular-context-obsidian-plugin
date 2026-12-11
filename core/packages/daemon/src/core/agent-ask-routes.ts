/** Etap 4, `/ask` from the terminal: the `modularos people` and `modularos ask` routes (`/api/agent/people`,
 *  `/api/agent/ask`, `/api/agent/ask/wait`, `/api/agent/ask/detach`). They pass the same verdict as every `/api/agent/*`
 *  route (R1–R5; R6, the switch "Let agents change modularOS", does not apply: the gate of `/ask` is the person's
 *  "Install /ask"), so a remote client, a process the service started (the Superagent among them), an unknown caller
 *  and a session in a foreign turn get nothing. The session is the verdict's (`facts.sid`), never a field of the body.
 *
 *  The service sends codes only: a stage from a closed list (`ask-line.ts`), a safe name, a refusal code. The command
 *  holds the sentences. The answer text leaves only from `ask/wait`, once, for the session that asked, when that
 *  session asks permission questions (`AgentAsks.returnAnswer`).
 *
 *  `ask {typed:true}` (the skill's command): the text is the one the person typed, kept from `UserPromptSubmit`
 *  (`TypedAsks`); with the service's consent it is sent at once, otherwise it waits for "Send" in the app. `ask {to,
 *  text}` (an agent's own question, the name from argv and the text from stdin): always waits for "Send". */
import type { IncomingMessage, ServerResponse } from "node:http";
import type { TakenAsk } from "../multiplayer/ask-typed";
import { ASK_FINAL, ASK_STAGES, safeAskName, type AskStage } from "../multiplayer/ask-line";

export const AGENT_ASK_ROUTES = {
  people: "/api/agent/people",
  ask: "/api/agent/ask",
  wait: "/api/agent/ask/wait",
  detach: "/api/agent/ask/detach",
} as const;

/** Longest single wait of `ask/wait` (the command asks again; a 10-minute Bash call holds several). */
export const ASK_WAIT_MAX_S = 25;
const POLL_MS = 400;

/** What the Multiplayer flow answers (`MultiplayerFlow.askBridge`). `off` = Multiplayer off or not started;
 *  `asks-off` = questions from agents are off (the person turns them on with "Install /ask"). */
export interface AgentAskBridge {
  people(): Promise<{ name: string; state: string }[] | "off" | "asks-off">;
  /** A typed `/ask`: `consent` = the service's one-time consent for exactly this text and session. */
  typed(sid: string, taken: TakenAsk): Promise<AskReply>;
  /** `modularos ask PERSON` with the question on stdin: a request that waits for "Send". */
  propose(sid: string, person: string, text: string): Promise<AskReply>;
  position(sid: string): Promise<{ stage: AskStage; minutes?: number; name: string; outId: string | null } | null | "off" | "asks-off">;
  answer(sid: string, outId: string): Promise<{ text: string; from: string; viaAgent: boolean } | "permissions" | "not-saved" | "returned" | null>;
  detach(sid: string): Promise<"withdrawn" | "kept" | "none">;
}

export type AskReply =
  | { result: "sent"; name: string; masked: number }
  | { result: "waiting"; name: string }
  | { result: "refused"; code: string; retryAfter?: number; names?: string[] };

export interface AgentAskRouteDeps {
  bridge: AgentAskBridge | null;
  /** The kept text of a typed `/ask` of the session (spent). */
  take(sid: string): TakenAsk | null;
  /** An outside send (phone, another person, another Mac) to the session is under way, or the turn is foreign. */
  outside(sid: string): boolean;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

const REFUSAL_CODE_RE = /^[a-z][a-z-]{1,40}$/;
const SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;
const PERSON_MAX = 64;
const TEXT_MAX = 4000;
/** Names a refusal may carry (the people to ask, or the candidates of an ambiguous name), each a safe name. */
const NAMES_MAX = 8;

function send(res: ServerResponse, status: number, data: unknown): void {
  if (res.headersSent || res.writableEnded) return;
  const body = JSON.stringify(data);
  res.writeHead(status, { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "content-length": Buffer.byteLength(body) });
  res.end(body);
}

/** Only codes leave: a stage from the list, a whole number, safe names. */
function cleanReply(r: AskReply): AskReply {
  if (r.result === "sent") return { result: "sent", name: r.name, masked: Number.isInteger(r.masked) && r.masked >= 0 ? r.masked : 0 };
  if (r.result === "waiting") return { result: "waiting", name: r.name };
  const names = Array.isArray(r.names) ? [...new Set(r.names.map(safeAskName).filter(Boolean))].slice(0, NAMES_MAX) : [];
  return { result: "refused", code: REFUSAL_CODE_RE.test(r.code) ? r.code : "failed", ...(typeof r.retryAfter === "number" ? { retryAfter: Math.ceil(r.retryAfter) } : {}),
    ...(names.length ? { names } : {}) };
}

/** One of the four routes (the verdict has passed). `sid` = the verdict's session of an agent caller (null = a person in
 *  Terminal or a caller without a session). */
export async function askRoute(req: IncomingMessage, res: ServerResponse, url: URL, route: keyof typeof AGENT_ASK_ROUTES,
  body: Record<string, unknown>, sid: string | null, d: AgentAskRouteDeps): Promise<true> {
  const b = d.bridge;
  if (route === "people") {
    if (!b) { send(res, 200, { result: "off" }); return true; }
    const p = await b.people().catch(() => "off" as const);
    if (p === "off" || p === "asks-off") { send(res, 200, { result: p }); return true; }
    send(res, 200, { result: "people", people: p.map((x) => ({ name: x.name, state: x.state })) });
    return true;
  }
  if (!sid || !SID_RE.test(sid)) { send(res, 403, { ok: false, error: "no-session", sentence: "this works only from an agent session that modularOS knows.", next: "run it from your Claude or Codex session." }); return true; }
  if (!b) { send(res, 200, { result: "refused", code: "off" }); return true; }
  switch (route) {
    case "ask": {
      const keys = Object.keys(body);
      if (body.typed === true && keys.length === 1) {
        const taken = d.take(sid);
        if (!taken) { send(res, 200, { result: "none" }); return true; }
        // The consent holds only while nothing from outside reaches this session.
        const t: TakenAsk = { text: taken.text, consent: taken.consent && !d.outside(sid) };
        const r = await b.typed(sid, t).catch((): AskReply => ({ result: "refused", code: "failed" }));
        d.log?.("agent.ask", { how: "typed", consent: t.consent, result: r.result });
        send(res, 200, cleanReply(r));
        return true;
      }
      if (keys.length === 2 && typeof body.to === "string" && typeof body.text === "string"
        && body.to.trim() && body.to.length <= PERSON_MAX && !/[\u0000-\u001f]/.test(body.to) && [...body.text].length <= TEXT_MAX) {
        const r = await b.propose(sid, body.to.trim(), body.text).catch((): AskReply => ({ result: "refused", code: "failed" }));
        d.log?.("agent.ask", { how: "agent", result: r.result });
        send(res, 200, cleanReply(r));
        return true;
      }
      send(res, 400, { ok: false, error: "bad-value", sentence: "this value is not allowed here.", next: "run modularos ask --help." });
      return true;
    }
    case "wait": {
      const after = url.searchParams.get("after") ?? "";
      const waitS = Math.min(ASK_WAIT_MAX_S, Math.max(0, Number(url.searchParams.get("wait") ?? "0") || 0));
      const deadline = Date.now() + waitS * 1000;
      let gone = false;
      const onClose = () => { gone = true; };
      req.socket.once("close", onClose);
      try {
        for (;;) {
          const p = await b.position(sid).catch(() => null);
          if (p === "off" || p === "asks-off") { send(res, 200, { result: p }); return true; }
          if (!p) { send(res, 200, { result: "none" }); return true; }
          const stage: AskStage = (ASK_STAGES as readonly string[]).includes(p.stage) ? p.stage : "failed";
          const minutes = Number.isInteger(p.minutes) && p.minutes! >= 0 ? p.minutes : undefined;
          if (stage === "answered" && p.outId) {
            const a = await b.answer(sid, p.outId).catch(() => "not-saved" as const);
            if (a && typeof a === "object") {
              d.log?.("agent.ask", { how: "answer", result: "returned" });
              send(res, 200, { result: "answer", name: p.name, from: a.from, viaAgent: a.viaAgent, text: a.text });
              return true;
            }
            send(res, 200, { result: "answered-elsewhere", name: p.name, reason: a ?? "returned" });
            return true;
          }
          const key = `${stage}:${minutes ?? ""}`;
          if (key !== after || ASK_FINAL.has(stage) || gone || Date.now() >= deadline) {
            send(res, 200, { result: "position", stage, ...(minutes !== undefined ? { minutes } : {}), name: p.name, key });
            return true;
          }
          await new Promise<void>((r) => { const t = setTimeout(r, POLL_MS); t.unref?.(); });
        }
      } finally { req.socket.off("close", onClose); }
    }
    case "detach": {
      const r = await b.detach(sid).catch(() => "none" as const);
      send(res, 200, { result: r });
      return true;
    }
  }
}
