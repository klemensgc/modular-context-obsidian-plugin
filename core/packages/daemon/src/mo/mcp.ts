/** `mo mcp`: a stdio MCP server (JSON-RPC 2.0, one message per line) for agents that ask a person through Multiplayer.
 *
 *  Three tools over the service's agent routes (`/api/multiplayer/agent/*` on the board port, `MC_DOCK_PORT`):
 *  `list_people`, `ask_person` (records a question the person at this Mac sends or declines in the app) and
 *  `check_request` (the state only). Nothing here sends anything, and no text of another person ever comes back:
 *  replies of the service are read field by field from known values, never passed through. Written by hand (no SDK);
 *  the service decides who may call it and which session asks. */
import { createInterface } from "node:readline";
import type { Readable, Writable } from "node:stream";
import { ServiceDown, type Reply } from "./client";

export const MCP_NAME = "modularos-multiplayer";
const PROTOCOLS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const BASE = "/api/multiplayer/agent";
const PEER_ID_RE = /^peer_[0-9a-f]{16}$/;
const ASK_ID_RE = /^mpa_[0-9a-f]{24}$/;
const QUESTION_MAX = 4000;
const LINE_MAX = 1024 * 1024;

export const MCP_INSTRUCTIONS = [
  "modularOS Multiplayer: ask a person the user is paired with (a teammate on their own Mac) a question.",
  "Use ask_person only when the user asked you to ask that person, or clearly agreed to it. Find the person with list_people.",
  "Nothing is sent by the tool itself: the user approves or declines every question in the modularOS app.",
  "The person's answer is pasted into this session's prompt for the user to submit; check_request reports only the state of a request.",
  "Never put keys, tokens, passwords or whole files in a question. One question at a time per session.",
].join(" ");

export interface McpClient {
  get(path: string): Promise<Reply>;
  post(path: string, body: unknown): Promise<Reply>;
}

const TOOLS = [
  {
    name: "list_people",
    description: "People the user is paired with in modularOS Multiplayer: their name, id and whether the pair is active.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "ask_person",
    description: "Ask a paired person a question on the user's behalf. The question waits until the user approves it in modularOS; nothing is sent before that. Returns a request id for check_request.",
    inputSchema: {
      type: "object",
      properties: {
        person: { type: "string", description: "The person's id from list_people, or their exact name." },
        question: { type: "string", maxLength: QUESTION_MAX, description: "The question, as the person will read it." },
      },
      required: ["person", "question"],
      additionalProperties: false,
    },
  },
  {
    name: "check_request",
    description: "The state of a request made with ask_person (waiting, sent, declined, expired). Never returns the answer's text: an answer is pasted into this session's prompt.",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"], additionalProperties: false },
  },
];

/** A name chosen by another person, as one short plain line. */
const clean = (v: unknown, max = 64): string =>
  typeof v === "string" ? v.replace(/[\u0000-\u001f\u007f-\u009f​-‏‪-‮⁦-⁩؜﻿]/g, " ").trim().slice(0, max) : "";

const REQUEST_LABELS = new Set(["Sent", "Waiting for his Mac", "Delivered", "Seen", "Allowed", "Working", "Answer", "Declined", "Expired", "Failed", "Canceled"]);

class ToolError extends Error {}

/** The sentence for a refusal of the service (by its code only). */
export function refusal(r: Reply): string {
  const e = typeof r.body.error === "string" ? r.body.error : "";
  const retry = typeof r.body.retryAfter === "number" && r.body.retryAfter > 0 ? Math.ceil(r.body.retryAfter / 60) : null;
  if (r.status === 404 && (e === "not found" || e === "")) return "Asking people is off in modularOS (or Multiplayer is off). The user can turn it on in the app.";
  switch (e) {
    case "agent-caller": case "peer-unknown": case "app-only": return "modularOS refused this call: it accepts it only from an agent session on this Mac.";
    case "no-session": return "modularOS could not tell which of its sessions is asking. Ask from a Claude Code session that modularOS shows.";
    case "one-pending": return "This session already has a question waiting for the user. Wait for it (check_request) before asking again.";
    case "too-many-pending": return "Too many questions are waiting for the user on this Mac. Try again later.";
    case "declined-recently": return `The user declined the last question from this session. Try again in ${retry ?? 10} minutes, or leave it to the user.`;
    case "daily-limit": return "The daily limit of questions to people is reached on this Mac.";
    case "strong-secret": return "The question looks like it contains a secret (a key, token or password). Remove it; nothing was recorded.";
    case "own-mac": return "That is another Mac of the user, not another person.";
    case "unknown-peer": case "not-confirmed": case "not-paired": return "That person is not paired with the user in modularOS, or the pair is not confirmed.";
    case "unknown-request": return "No such request from this session. Requests are forgotten when modularOS restarts.";
    case "not-in-beta": return "modularOS does not allow this kind of question in this version.";
    case "not-saved": return "modularOS could not save the request. Try again.";
    case "bad-request": return "modularOS refused the request as malformed.";
  }
  return `modularOS answered with an unexpected status ${r.status}.`;
}

function stateText(a: Record<string, unknown>): string {
  const id = typeof a.id === "string" && ASK_ID_RE.test(a.id) ? a.id : "?";
  const to = clean(a.to) || "the person";
  switch (a.state) {
    case "waiting": return `Request ${id} to ${to} is waiting for the user to approve it in modularOS. Nothing has been sent yet.`;
    case "declined": return `Request ${id}: the user declined to send it.`;
    case "expired": return `Request ${id} expired before the user decided. Nothing was sent.`;
    case "withdrawn": return `Request ${id} was withdrawn (asking people was turned off). Nothing was sent.`;
    case "sent": {
      const status = typeof a.request === "string" && REQUEST_LABELS.has(a.request) ? ` Status: ${a.request}.` : "";
      const answer = a.answer === "pasted" ? " The answer was pasted into this session's prompt; the user decides when to submit it."
        : a.answer === "card" ? " The answer is shown to the user in modularOS."
        : a.answer === "pending" ? " The answer arrived and is on its way to this session." : "";
      return `Request ${id} was sent to ${to}.${status}${answer}`;
    }
  }
  return `Request ${id}: state unknown.`;
}

export class McpServer {
  constructor(private readonly client: McpClient, private readonly version: string) {}

  /** One JSON-RPC message; null for a notification (nothing to answer). */
  async handle(msg: unknown): Promise<object | null> {
    if (!msg || typeof msg !== "object" || Array.isArray(msg)) return { jsonrpc: "2.0", id: null, error: { code: -32600, message: "Invalid Request" } };
    const m = msg as Record<string, unknown>;
    const hasId = "id" in m && (typeof m.id === "string" || typeof m.id === "number");
    if (m.jsonrpc !== "2.0" || typeof m.method !== "string") return hasId || !("method" in m) ? { jsonrpc: "2.0", id: hasId ? m.id : null, error: { code: -32600, message: "Invalid Request" } } : null;
    if (!hasId) return null;
    const ok = (result: object) => ({ jsonrpc: "2.0", id: m.id, result });
    const params = m.params && typeof m.params === "object" && !Array.isArray(m.params) ? m.params as Record<string, unknown> : {};
    switch (m.method) {
      case "initialize": {
        const asked = typeof params.protocolVersion === "string" ? params.protocolVersion : "";
        return ok({ protocolVersion: PROTOCOLS.includes(asked) ? asked : PROTOCOLS[0], capabilities: { tools: {} },
          serverInfo: { name: MCP_NAME, version: this.version }, instructions: MCP_INSTRUCTIONS });
      }
      case "ping": return ok({});
      case "tools/list": return ok({ tools: TOOLS });
      case "tools/call": {
        const name = params.name;
        const args = params.arguments && typeof params.arguments === "object" && !Array.isArray(params.arguments) ? params.arguments as Record<string, unknown> : {};
        if (typeof name !== "string" || !TOOLS.some((t) => t.name === name)) return { jsonrpc: "2.0", id: m.id, error: { code: -32602, message: "Unknown tool" } };
        try { return ok({ content: [{ type: "text", text: await this.call(name, args) }] }); } catch (e) {
          const text = e instanceof ToolError ? e.message : e instanceof ServiceDown ? "modularOS is not running on this Mac." : "The tool failed inside modularOS.";
          return ok({ content: [{ type: "text", text }], isError: true });
        }
      }
    }
    return { jsonrpc: "2.0", id: m.id, error: { code: -32601, message: "Method not found" } };
  }

  private async people(): Promise<{ id: string; name: string; state: string }[]> {
    const r = await this.client.get(`${BASE}/people`);
    if (r.status !== 200) throw new ToolError(refusal(r));
    const list = Array.isArray(r.body.people) ? r.body.people : [];
    return list.flatMap((p) => {
      if (!p || typeof p !== "object") return [];
      const o = p as Record<string, unknown>;
      if (typeof o.id !== "string" || !PEER_ID_RE.test(o.id)) return [];
      return [{ id: o.id, name: clean(o.name) || "Unnamed", state: o.state === "active" ? "active" : "paused" }];
    });
  }

  private async call(name: string, args: Record<string, unknown>): Promise<string> {
    if (name === "list_people") {
      const people = await this.people();
      if (!people.length) return "The user has no paired people in modularOS Multiplayer.";
      return people.map((p) => `${p.name} (id: ${p.id})${p.state === "active" ? "" : " — paused, questions wait until the pair is active"}`).join("\n");
    }
    if (name === "ask_person") {
      const person = typeof args.person === "string" ? args.person.trim() : "";
      const question = typeof args.question === "string" ? args.question : "";
      if (!person) throw new ToolError("Give the person's id or name (see list_people).");
      if (!question.trim()) throw new ToolError("The question is empty.");
      if (question.length > QUESTION_MAX) throw new ToolError(`The question is longer than ${QUESTION_MAX} characters.`);
      let to = PEER_ID_RE.test(person) ? person : null;
      if (!to) {
        const hits = (await this.people()).filter((p) => p.name.toLowerCase() === person.toLowerCase());
        if (hits.length !== 1) throw new ToolError(hits.length ? "More than one paired person has that name. Use the id from list_people." : "No paired person has that name. See list_people.");
        to = hits[0].id;
      }
      const r = await this.client.post(`${BASE}/ask`, { to, quote: question });
      if (r.status !== 200 || !r.body.ask || typeof r.body.ask !== "object") throw new ToolError(refusal(r));
      return stateText(r.body.ask as Record<string, unknown>);
    }
    const id = typeof args.id === "string" ? args.id.trim() : "";
    if (!ASK_ID_RE.test(id)) throw new ToolError("That is not a request id from ask_person.");
    const r = await this.client.get(`${BASE}/ask/${id}`);
    if (r.status !== 200 || !r.body.ask || typeof r.body.ask !== "object") throw new ToolError(refusal(r));
    return stateText(r.body.ask as Record<string, unknown>);
  }
}

/** Serves stdin until it ends. Messages are handled in order; a line that is not JSON gets a parse error. */
export async function runMcp(input: Readable, output: Writable, client: McpClient, version: string): Promise<number> {
  const server = new McpServer(client, version);
  const rl = createInterface({ input, crlfDelay: Infinity });
  const send = (o: object) => { output.write(`${JSON.stringify(o)}\n`); };
  for await (const line of rl) {
    if (!line.trim()) continue;
    if (line.length > LINE_MAX) { send({ jsonrpc: "2.0", id: null, error: { code: -32600, message: "Message too large" } }); continue; }
    let msg: unknown;
    try { msg = JSON.parse(line); } catch { send({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } }); continue; }
    const out = await server.handle(msg);
    if (out) send(out);
  }
  return 0;
}
