/** Multiplayer: the answer to a request to another person's agent, at the sender (lines Z-51, Z-52) and the approval
 *  routes outside the beta (Z-30). Nora asked Sam's agent; the answer is typed into Nora's waiting session only when
 *  every condition holds at that moment, as data between her own markers, once; otherwise it stays a card. */
import test from "node:test";
import assert from "node:assert/strict";
import { APP, delivered, pairNodes, settle, type FlowNode } from "./testing/flow-rig";
import { mintHumanApproval } from "./trust-store";
import { localApi, NOT_APP, peerAt, startPeopleRig, type PeopleRig } from "./testing/people";
import type { OutboundTask } from "./types";

const SID_N = "aaaaaaaa-1111-4111-8111-111111111111";
const SID_S = "bbbbbbbb-2222-4222-8222-222222222222";

/** Nora's outgoing task as if Sam's answer had just been read (`answered`, delivery pending), sealed like a real one. */
async function answered(n: FlowNode, s: FlowNode, over: Partial<OutboundTask> = {}, kind: OutboundTask["kind"] = "ask-agent"): Promise<OutboundTask> {
  const t = await n.core.createOutbound({ peerId: peerAt(n, s).peerId, kind, quote: "Which port?", attachment: null, returnTo: SID_N });
  n.core.store.updateOutbound(t.id, { state: "answered", answer: { text: "Port 8080.", truncated: false, masked: 0 }, delivery: "pending",
    statusAt: { ...t.statusAt, answer: n.core.store.getOutbound(t.id)!.createdAt }, ...over });
  return n.core.store.getOutbound(t.id)!;
}

async function deliver(n: FlowNode, t: OutboundTask): Promise<string> {
  n.flow.delivery.consider(n.core.store.getOutbound(t.id)!);
  await settle(n);
  return n.core.store.getOutbound(t.id)!.delivery!;
}

test("Z-51: an agent's answer goes into Nora's session only when every condition holds; each one false leaves a card and types nothing", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  try {
    await pairNodes(r, n, s);
    const peer = n.core.trust.byId(peerAt(n, s).peerId)!;
    const cases: [string, () => void, () => void, OutboundTask["kind"]][] = [
      ["a question answered by the person", () => undefined, () => undefined, "ask-person"],
      ["a Codex session that never asks (approval never)", () => { n.host.addSession({ sid: SID_N, agent: "codex", permissionMode: "bypassPermissions" }); }, () => undefined, "ask-agent"],
      ["a Codex session whose permission mode is not known", () => { n.host.addSession({ sid: SID_N, agent: "codex", permissionMode: null }); }, () => undefined, "ask-agent"],
      ["a session without permission questions", () => { n.host.addSession({ sid: SID_N, permissionMode: "bypassPermissions" }); }, () => undefined, "ask-agent"],
      ["a session whose permission mode is not known", () => { n.host.addSession({ sid: SID_N, name: "nora-api", permissionMode: null }); }, () => undefined, "ask-agent"],
      ["the pair paused", () => { peer.state = "paused"; }, () => { peer.state = "active"; }, "ask-agent"],
      ["requests not accepted", () => { n.core.store.setConfig({ acceptRequests: false }); }, () => { n.core.store.setConfig({ acceptRequests: true }); }, "ask-agent"],
      ["the session is gone", () => { n.host.removeSession(SID_N); }, () => undefined, "ask-agent"],
    ];
    for (const [label, before, after, kind] of cases) {
      n.host.addSession({ sid: SID_N, name: "nora-api", permissionMode: "default" });
      before();
      const t = await answered(n, s, {}, kind);
      assert.equal(await deliver(n, t), "card-only", label);
      after();
      assert.equal(n.host.sends.filter((x) => x.caller === "peer-answer").length, 0, `${label}: nothing typed`);
    }
    // The pair removed after the send.
    n.host.addSession({ sid: SID_N, name: "nora-api", permissionMode: "default" });
    const gone = await answered(n, s);
    n.core.trust.remove(mintHumanApproval(APP, "remove", peer.peerId, r.clock.now(), { sealed: true })!, peer.peerId);
    assert.equal(await deliver(n, gone), "card-only", "the pair removed");
    assert.equal(n.host.sends.filter((x) => x.caller === "peer-answer").length, 0);
  } finally { await r.close(); }
});

test("Z-51: with every condition true the answer is typed once, between Nora's own markers", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  try {
    await pairNodes(r, n, s);
    n.host.addSession({ sid: SID_N, name: "nora-api", permissionMode: "default" });
    const t = await answered(n, s);
    assert.equal(await deliver(n, t), "delivered-to-agent");
    n.flow.delivery.consider(n.core.store.getOutbound(t.id)!);
    await settle(n);
    const typed = n.host.sends.filter((x) => x.caller === "peer-answer");
    assert.equal(typed.length, 1, "once");
    const m = /<<<MP-([a-z2-7]{12}) answer/.exec(typed[0].text);
    assert.ok(m && typed[0].text.includes(`MP-${m[1]} answer>>>`) && typed[0].text.includes("Port 8080."));
  } finally { await r.close(); }
});

test("Z-51: Nora's Codex session that asks gets the answer pasted once; where InputService cannot type into Codex it stays a card with the reason", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  try {
    await pairNodes(r, n, s);
    n.host.addSession({ sid: SID_N, name: "nora-codex", agent: "codex", permissionMode: "default" });
    const t = await answered(n, s);
    assert.equal(await deliver(n, t), "delivered-to-agent");
    assert.equal(n.core.store.getOutbound(t.id)!.deliveryNote, "pasted");
    const typed = n.host.sends.filter((x) => x.caller === "peer-answer");
    assert.equal(typed.length, 1, "once");
    assert.deepEqual([typed[0].sid, typed[0].result.outcome], [SID_N, "typed-not-submitted"], "pasted, never submitted");
    for (const [reason, note] of [["unsupported", "codex"], ["unsupported-terminal", "terminal-app"]] as const) {
      n.host.refuse = [reason];
      const u = await answered(n, s);
      assert.equal(await deliver(n, u), "card-only", reason);
      assert.equal(n.core.store.getOutbound(u.id)!.deliveryNote, note);
    }
  } finally { await r.close(); }
});

test("Z-52: control characters in an answer from the other Mac never reach Nora's terminal, even when that Mac sends them", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    n.host.addSession({ sid: SID_N, name: "nora-api", permissionMode: "default" });
    s.host.addSession({ sid: SID_S, name: "work" });
    const pv = await apiN.call("POST", "outbox/preview", { to: peerAt(n, s).peerId, kind: "ask-agent", quote: "Which port?", returnTo: SID_N });
    const sent = await apiN.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken });
    await delivered(n, sent.json.task.id);
    const inS = s.core.store.listInbound()[0];
    const row = (await apiS.call("GET", `inbox/${inS.id}/agents`)).json.agents.find((x: { sid: string }) => x.sid === SID_S);
    assert.equal((await apiS.call("POST", `inbox/${inS.id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await settle(s);
    s.host.reply(SID_S, "Port 8080.");
    s.host.stop(SID_S);
    await settle(s);
    // A changed or older service on Sam's Mac hands out raw characters.
    s.core.store.updateInbound(inS.id, { answer: { text: "Port \u001b]0;x\u0007 8080.\r\u2028done", truncated: false, masked: 0 } });
    for (let i = 0; i < 10 && n.core.store.getOutbound(sent.json.task.id)!.state !== "answered"; i++) { r.clock.advance(15_000); await n.core.tick(); }
    await settle(n);
    const typed = n.host.sends.filter((x) => x.caller === "peer-answer");
    assert.equal(typed.length, 1);
    assert.ok(!/[\u001b\r\u2028\u0007]/.test(typed[0].text), "no ESC, CR, BEL or line separator");
    assert.ok(typed[0].text.includes("\ufffd"));
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("Z-30: outside the beta answer review sends only from the app (403 app-only before anything changes); the beta refuses it for everyone", async () => {
  const r = await startPeopleRig(["n", "s"], { beta: false });
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    s.host.addSession({ sid: SID_S, name: "work" });
    assert.equal((await apiS.call("POST", "settings", { reviewAnswers: true })).status, 200);
    const pv = await apiN.call("POST", "outbox/preview", { to: peerAt(n, s).peerId, kind: "ask-agent", quote: "Which port?" });
    const sent = await apiN.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken });
    await delivered(n, sent.json.task.id);
    const inS = s.core.store.listInbound()[0];
    const hash = (await apiS.call("GET", `inbox/${inS.id}`)).json.card.contentHash;
    const out = await apiS.call("POST", `inbox/${inS.id}/allow`, { contentHash: hash, agent: SID_S }, NOT_APP);
    assert.deepEqual([out.status, out.json.error], [403, "app-only"], "allow from outside the app");
    assert.equal(s.core.store.getInbound(inS.id)!.state, "received");
    assert.equal(s.host.sends.length, 0);
    assert.equal((await apiS.call("POST", `inbox/${inS.id}/allow`, { contentHash: hash, agent: SID_S })).status, 200);
    await settle(s);
    s.host.reply(SID_S, "Port 8080.");
    s.host.stop(SID_S);
    await settle(s);
    assert.equal(s.core.store.getInbound(inS.id)!.state, "answer-ready");
    const res = await apiS.call("POST", `inbox/${inS.id}/send`, {}, NOT_APP);
    assert.deepEqual([res.status, res.json.error], [403, "app-only"], "send from outside the app");
    assert.equal(s.core.store.getInbound(inS.id)!.state, "answer-ready");
    assert.equal((await apiS.call("POST", `inbox/${inS.id}/send`, {})).status, 200);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});
