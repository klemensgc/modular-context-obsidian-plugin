/** Multiplayer: an agent of Nora's Mac asks Sam a question. The setting is off by default (the agent routes answer 404);
 *  on, the agent records a request and nothing is queued until the app process sends it; the session is the one the
 *  service resolved, never one named in the body; limits; the send previews again and compares the content hash; the
 *  answer goes back into that session pasted without Enter, and the agent reads states only. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import type { PeerInfo } from "../core/peer-guard";
import { AGENT_ASKS_FILE, ASK_DAY_MAX, ASK_PENDING_PER_MAC, ASK_QUIET_MS, ASK_TTL_MS } from "./agent-asks";
import type { FlowHost } from "./host";
import { APP, pairNodes, settle, type FlowNode } from "./testing/flow-rig";
import { journalOf, localApi, NOT_APP, peerAt, startPeopleRig, type Api, type PeopleRig } from "./testing/people";

const SID_N = "aaaaaaaa-1111-4111-8111-111111111111";
const SID_OTHER = "cccccccc-3333-4333-8333-333333333333";
/** The process of Nora's Claude Code session (an ancestor of the agent's tool process). */
const SESSION_PID = 7001;
const ASKING: PeerInfo = { pid: 7300, kind: "agent", agent: "claude", agentSid: null, chain: [7300, 7200, SESSION_PID, 1] };
const SECRET = ["ghp_", "N0r4S4m1a2B3c4D5e6F7", "g8H9i0J1k2L3m4N5o6P7"].join("");
const HEX = "3f9a1c7e5b2d4086af1e9c3b7d5a2e4f6c8b0d1e";

interface Ctx { r: PeopleRig; n: FlowNode; s: FlowNode; api: Api; to: string }

/** Nora and Sam paired; Nora's session SID_N is on her board and its process is SESSION_PID. */
async function rig(on: boolean): Promise<Ctx> {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  await pairNodes(r, n, s);
  n.host.addSession({ sid: SID_N, name: "nora-api", permissionMode: "default" });
  // A stand-in for the board: each session is identified by the pid of its process in the caller's chain.
  const pids = new Map<number, string>([[SESSION_PID, SID_N]]);
  (n.host as FlowHost).sessionOfChain = (chain: number[]) => {
    const hits = new Set(chain.map((p) => pids.get(p)).filter((x): x is string => !!x));
    return hits.size === 1 ? [...hits][0] : null;
  };
  (n.host as unknown as { pids: Map<number, string> }).pids = pids;
  const api = await localApi(r, n);
  if (on) assert.equal((await api.call("POST", "agent/settings", { agentAsks: true }, APP)).status, 200);
  return { r, n, s, api, to: peerAt(n, s).peerId };
}

const close = async (c: Ctx) => { await c.api.close(); await c.r.close(); };
const agentIn = (pid: number, agentPid = pid + 300): PeerInfo => ({ pid: agentPid, kind: "agent", agent: "claude", agentSid: null, chain: [agentPid, pid, 1] });

test("off by default: the three agent routes answer 404 to an agent and to a human, the rest of Multiplayer is unchanged; only the app turns it on, written first", async () => {
  const c = await rig(false);
  try {
    for (const as of [ASKING, NOT_APP, APP]) {
      for (const [m, p, b] of [["GET", "agent/people"], ["POST", "agent/ask", { to: c.to, quote: "Which port?" }], ["GET", `agent/ask/mpa_${"0".repeat(24)}`]] as const) {
        const res = await c.api.call(m, p, b, as);
        assert.deepEqual([res.status, res.json.error], [404, "not found"], `${as.kind} ${m} ${p}`);
      }
    }
    assert.equal((await c.api.call("GET", "status", undefined, APP)).status, 200);
    assert.equal((await c.api.call("GET", "outbox", undefined, APP)).status, 200);
    assert.equal(c.n.core.store.listOutbound().length, 0);
    // Another human process cannot turn it on; an agent cannot touch the setting at all.
    assert.deepEqual([(await c.api.call("POST", "agent/settings", { agentAsks: true }, NOT_APP)).json.error], ["app-only"]);
    assert.deepEqual([(await c.api.call("POST", "agent/settings", { agentAsks: true }, ASKING)).json.error], ["agent-caller"]);
    assert.equal((await c.api.call("GET", "agent/settings", undefined, APP)).json.agentAsks, false);
    assert.equal(existsSync(join(c.n.dir, AGENT_ASKS_FILE)), false);
    const on = await c.api.call("POST", "agent/settings", { agentAsks: true }, APP);
    assert.deepEqual([on.status, on.json.agentAsks], [200, true]);
    assert.equal(JSON.parse(readFileSync(join(c.n.dir, AGENT_ASKS_FILE), "utf8")).on, true, "on disk");
    assert.equal((await c.api.call("GET", "agent/people", undefined, ASKING)).status, 200);
    // Off from any human, at once.
    assert.equal((await c.api.call("POST", "agent/settings", { agentAsks: false }, NOT_APP)).status, 200);
    assert.equal((await c.api.call("GET", "agent/people", undefined, ASKING)).status, 404);
  } finally { await close(c); }
});

test("on: the agent records a request and the outbox stays empty until the app sends it; the agent and another human process get 403 on send, decline and the list", async () => {
  const c = await rig(true);
  try {
    const people = await c.api.call("GET", "agent/people", undefined, ASKING);
    assert.deepEqual(people.json.people, [{ id: c.to, name: "S", state: "active" }], "name and pair state only");
    const ask = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Which port does staging use?" }, ASKING);
    assert.equal(ask.status, 200, JSON.stringify(ask.json));
    assert.equal(ask.json.ask.state, "waiting");
    assert.equal(JSON.stringify(ask.json).includes("staging"), false, "the agent's view carries no text");
    const id = ask.json.ask.id as string;
    assert.equal(c.n.core.store.listOutbound().length, 0, "nothing queued");
    for (const as of [ASKING, NOT_APP]) {
      const want = as.kind === "agent" ? "agent-caller" : "app-only";
      assert.deepEqual([(await c.api.call("POST", `agent/ask/${id}/send`, {}, as)).status, (await c.api.call("POST", `agent/ask/${id}/send`, {}, as)).json.error], [403, want]);
      assert.equal((await c.api.call("POST", `agent/ask/${id}/decline`, {}, as)).json.error, want);
      assert.equal((await c.api.call("GET", "agent/asks", undefined, as)).json.error, want);
    }
    assert.equal(c.n.core.store.listOutbound().length, 0, "still nothing queued");
    const list = await c.api.call("GET", "agent/asks", undefined, APP);
    assert.equal(list.json.asks[0].quote, "Which port does staging use?");
    assert.equal(list.json.asks[0].session.name, "nora-api", "the name comes from the board");
    const sent = await c.api.call("POST", `agent/ask/${id}/send`, {}, APP);
    assert.equal(sent.status, 200, JSON.stringify(sent.json));
    const out = c.n.core.store.listOutbound();
    assert.equal(out.length, 1);
    assert.deepEqual([out[0].kind, out[0].returnTo, out[0].quote], ["ask-person", SID_N, "Which port does staging use?"]);
    const check = await c.api.call("GET", `agent/ask/${id}`, undefined, ASKING);
    assert.deepEqual([check.json.ask.state, check.json.ask.request], ["sent", "Sent"]);
    // The trail of every send: the app's list and the journal.
    const after = await c.api.call("GET", "agent/asks", undefined, APP);
    assert.deepEqual(after.json.sent.map((e: { outboundId: string }) => e.outboundId), [out[0].id]);
    assert.ok((await journalOf(c.n)).some((l) => l.ev === "agent-ask.sent" && l.taskId === out[0].id && l.caller === "app"));
    assert.equal((await c.api.call("POST", `agent/ask/${id}/send`, {}, APP)).json.error, "bad-state", "sent once");
  } finally { await close(c); }
});

test("the session comes only from the caller: a session id in the body is a schema error, an unresolved session is 409, argv and chain must agree", async () => {
  const c = await rig(true);
  try {
    for (const extra of [{ sid: SID_N }, { sessionId: SID_N }, { returnTo: SID_N }, { kind: "ask-agent" }, { attachment: { diff: "x" } }]) {
      const res = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Q?", ...extra }, ASKING);
      assert.deepEqual([res.status, res.json.error], [400, "bad-request"], JSON.stringify(extra));
    }
    const lost = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Q?" }, { pid: 9300, kind: "agent", agent: "claude", agentSid: null, chain: [9300, 9200, 1] });
    assert.deepEqual([lost.status, lost.json.error], [409, "no-session"]);
    // The app itself has no session: nothing to answer into.
    assert.equal((await c.api.call("POST", "agent/ask", { to: c.to, quote: "Q?" }, APP)).json.error, "no-session");
    // A session id in argv that is on the board counts; one that disagrees with the chain is no answer.
    c.n.host.addSession({ sid: SID_OTHER, name: "other" });
    const argv = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Q?" }, { pid: 9301, kind: "agent", agent: "claude", agentSid: SID_N, chain: [9301, 1] });
    assert.equal(argv.status, 200);
    const both = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Q?" }, { ...ASKING, agentSid: SID_OTHER });
    assert.deepEqual([both.status, both.json.error], [409, "no-session"]);
    // Another session cannot read the request.
    const id = argv.json.ask.id as string;
    (c.n.host as unknown as { pids: Map<number, string> }).pids.set(8001, SID_OTHER);
    assert.equal((await c.api.call("GET", `agent/ask/${id}`, undefined, agentIn(8001))).status, 404);
    assert.equal((await c.api.call("GET", `agent/ask/${id}`, undefined, ASKING)).status, 200);
  } finally { await close(c); }
});

test("limits: one waiting request per session (the same question again is the same request), five per Mac, quiet after a decline, a daily cap", async () => {
  const c = await rig(true);
  try {
    const pids = (c.n.host as unknown as { pids: Map<number, string> }).pids;
    const a = await c.api.call("POST", "agent/ask", { to: c.to, quote: "First?" }, ASKING);
    assert.equal((await c.api.call("POST", "agent/ask", { to: c.to, quote: "First?" }, ASKING)).json.ask.id, a.json.ask.id);
    assert.equal((await c.api.call("POST", "agent/ask", { to: c.to, quote: "Second?" }, ASKING)).json.error, "one-pending");
    const sids: string[] = [SID_N];
    for (let i = 1; i < ASK_PENDING_PER_MAC + 1; i++) {
      const sid = `dddddddd-${String(i).padStart(4, "0")}-4444-8444-444444444444`;
      c.n.host.addSession({ sid, name: `s${i}` });
      pids.set(SESSION_PID + i, sid);
      sids.push(sid);
      const res = await c.api.call("POST", "agent/ask", { to: c.to, quote: `Q${i}?` }, agentIn(SESSION_PID + i));
      if (i < ASK_PENDING_PER_MAC) assert.equal(res.status, 200, `${i}`);
      else assert.deepEqual([res.status, res.json.error], [409, "too-many-pending"]);
    }
    // A decline keeps that session quiet for a while.
    assert.equal((await c.api.call("POST", `agent/ask/${a.json.ask.id}/decline`, {}, APP)).status, 200);
    const quiet = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Again?" }, ASKING);
    assert.deepEqual([quiet.status, quiet.json.error], [409, "declined-recently"]);
    assert.ok(quiet.json.retryAfter > 0);
    assert.equal((await c.api.call("GET", `agent/ask/${a.json.ask.id}`, undefined, ASKING)).json.ask.state, "declined");
    c.r.clock.advance(ASK_QUIET_MS);
    assert.equal((await c.api.call("POST", "agent/ask", { to: c.to, quote: "Again?" }, ASKING)).status, 200);
    // The daily cap: decline everything and ask again from every session until the cap is reached.
    let made = 1 + (ASK_PENDING_PER_MAC - 1) + 1;
    let capped = false;
    for (let round = 0; round < ASK_DAY_MAX && !capped; round++) {
      for (const x of (await c.api.call("GET", "agent/asks", undefined, APP)).json.asks) {
        if (x.state === "waiting") await c.api.call("POST", `agent/ask/${x.id}/decline`, {}, APP);
      }
      c.r.clock.advance(ASK_QUIET_MS);
      for (let i = 0; i < sids.length && !capped; i++) {
        const res = await c.api.call("POST", "agent/ask", { to: c.to, quote: `R${round}-${i}?` }, i === 0 ? ASKING : agentIn(SESSION_PID + i));
        if (res.status === 429) { assert.equal(res.json.error, "daily-limit"); capped = true; }
        else if (res.status === 200) made++;
      }
    }
    assert.equal(capped, true);
    assert.equal(made, ASK_DAY_MAX);
    // The cap is on disk: it holds after the service starts again.
    assert.equal(JSON.parse(readFileSync(join(c.n.dir, AGENT_ASKS_FILE), "utf8")).created.length, ASK_DAY_MAX);
  } finally { await close(c); }
});

test("send previews again: an expired preview token still sends the same content, a changed content hash sends nothing, a masked text needs the second consent, a strong secret is never recorded", async () => {
  const c = await rig(true);
  try {
    const a = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Port?" }, ASKING);
    // The preview lives as long as the request (24 h): its token is dropped here as if it had run out.
    (c.n.flow.outbound as unknown as { pending: Map<string, unknown> }).pending.clear();
    assert.equal((await c.api.call("POST", `agent/ask/${a.json.ask.id}/send`, {}, APP)).status, 200, "past the preview's lifetime");
    c.r.clock.advance(ASK_QUIET_MS);
    const b = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Branch?" }, ASKING);
    const kept = (c.n.flow.agentAsks as unknown as { asks: Map<string, { preview: { contentHash: string } }> }).asks.get(b.json.ask.id)!;
    kept.preview.contentHash = "changed";
    const changed = await c.api.call("POST", `agent/ask/${b.json.ask.id}/send`, {}, APP);
    assert.deepEqual([changed.status, changed.json.error], [409, "content-changed"]);
    assert.equal(c.n.core.store.listOutbound().length, 1, "nothing more queued");
    await c.api.call("POST", `agent/ask/${b.json.ask.id}/decline`, {}, APP);
    c.r.clock.advance(ASK_QUIET_MS);
    const m = await c.api.call("POST", "agent/ask", { to: c.to, quote: `Did ${HEX} land?` }, ASKING);
    const row = (await c.api.call("GET", "agent/asks", undefined, APP)).json.asks.find((x: { id: string }) => x.id === m.json.ask.id);
    assert.ok(row.masked.hits > 0 && typeof row.confirm === "string");
    assert.equal((await c.api.call("POST", `agent/ask/${m.json.ask.id}/send`, {}, APP)).json.error, "reconfirm-required");
    assert.equal((await c.api.call("POST", `agent/ask/${m.json.ask.id}/send`, { confirm: row.confirm }, APP)).status, 200);
    c.r.clock.advance(ASK_QUIET_MS);
    const strong = await c.api.call("POST", "agent/ask", { to: c.to, quote: `Use ${SECRET}` }, ASKING);
    assert.deepEqual([strong.status, strong.json.error], [422, "strong-secret"]);
    assert.equal((await c.api.call("GET", "agent/asks", undefined, APP)).json.asks.some((x: { quote: string }) => x.quote.includes("ghp_")), false);
    // A request nobody decided on expires.
    const late = await c.api.call("POST", "agent/ask", { to: c.to, quote: "Later?" }, ASKING);
    assert.equal(ASK_TTL_MS, 24 * 60 * 60 * 1000, "a request waits a day for the person");
    c.r.clock.advance(ASK_TTL_MS - 60_000);
    assert.equal((await c.api.call("GET", `agent/ask/${late.json.ask.id}`, undefined, ASKING)).json.ask.state, "waiting", "open at 23 h 59 min");
    c.r.clock.advance(60_000);
    assert.equal((await c.api.call("GET", `agent/ask/${late.json.ask.id}`, undefined, ASKING)).json.ask.state, "expired");
    assert.equal((await c.api.call("POST", `agent/ask/${late.json.ask.id}/send`, {}, APP)).json.error, "bad-state");
  } finally { await close(c); }
});

test("Sam's answer is pasted into the asking session without Enter and the agent reads only states; with the setting off it stays a card", async () => {
  const c = await rig(true);
  try {
    const ask = async (q: string) => {
      const a = await c.api.call("POST", "agent/ask", { to: c.to, quote: q }, ASKING);
      const sent = await c.api.call("POST", `agent/ask/${a.json.ask.id}/send`, {}, APP);
      assert.equal(sent.status, 200);
      return { askId: a.json.ask.id as string, outId: sent.json.task.id as string };
    };
    const answer = async (outId: string) => {
      const t = c.n.core.store.getOutbound(outId)!;
      c.n.core.store.updateOutbound(outId, { state: "answered", answer: { text: "Port 8080, ask Sam.", truncated: false, masked: 0 }, delivery: "pending",
        statusAt: { ...t.statusAt, answer: t.createdAt } });
      c.n.flow.delivery.consider(c.n.core.store.getOutbound(outId)!);
      await settle(c.n);
      return c.n.core.store.getOutbound(outId)!;
    };
    const one = await ask("Which port?");
    const t1 = await answer(one.outId);
    assert.deepEqual([t1.delivery, t1.deliveryNote], ["delivered-to-agent", "pasted"]);
    const typed = c.n.host.sends.filter((x) => x.caller === "peer-answer");
    assert.equal(typed.length, 1);
    assert.equal(typed[0].sid, SID_N);
    assert.ok(typed[0].text.includes("Port 8080"));
    const check = await c.api.call("GET", `agent/ask/${one.askId}`, undefined, ASKING);
    assert.deepEqual([check.json.ask.request, check.json.ask.answer], ["Answer", "pasted"]);
    assert.equal(JSON.stringify(check.json).includes("8080"), false, "never the answer's text");
    // Off: an answer to a request sent earlier stays a card.
    c.r.clock.advance(ASK_QUIET_MS);
    const two = await ask("Which branch?");
    assert.equal((await c.api.call("POST", "agent/settings", { agentAsks: false }, NOT_APP)).status, 200);
    const t2 = await answer(two.outId);
    assert.equal(t2.delivery, "card-only");
    assert.equal(c.n.host.sends.filter((x) => x.caller === "peer-answer").length, 1, "nothing more typed");
  } finally { await close(c); }
});
