import test from "node:test";
import assert from "node:assert/strict";
import { Commander } from "./commander";
import { startDockServer } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { buildDockAgent } from "./dock-model";
import { CommanderVoice } from "./commander-voice";
import { existsSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";

test("HTTP commander keeps planning separate from one-use sending and enforces same-origin/header checks", async () => {
  const row = buildDockAgent(Date.now(), { id: "p:0:1", sid: "session-one", tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  row.canPrompt = true;
  let deliveries = 0;
  const commander = new Commander({ bin: null, listAgents: () => [row], deliver: async () => { deliveries++; return { ok: true, message: "synthetic delivery" }; } });
  const server = await startDockServer(0, { listAgents: () => [row], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander }, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  try {
    const caps = await (await fetch(base + "/api/agents")).json();
    assert.equal(caps.commander.name, "Glauka");
    assert.equal(caps.commander.plannerAvailable, false);
    const request = { message: "Sprawdź syntetyczne testy", mode: "direct", agentIds: [row.id] };
    const crossOrigin = await fetch(base + "/api/commander/plan", { method: "POST", headers: { ...headers, Origin: "http://localhost:9999" }, body: JSON.stringify(request) });
    assert.equal(crossOrigin.status, 403);
    const missingHeader = await fetch(base + "/api/commander/plan", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(request) });
    assert.equal(missingHeader.status, 403);
    const planned = await (await fetch(base + "/api/commander/plan", { method: "POST", headers, body: JSON.stringify(request) })).json();
    assert.equal(planned.ok, true);
    assert.equal(deliveries, 0);
    const sent = await (await fetch(base + "/api/commander/send", { method: "POST", headers, body: JSON.stringify({ planId: planned.plan.id }) })).json();
    assert.equal(sent.results[0].message, "synthetic delivery");
    assert.equal(deliveries, 1);
    const replay = await fetch(base + "/api/commander/send", { method: "POST", headers, body: JSON.stringify({ planId: planned.plan.id }) });
    assert.equal(replay.status, 409);
    assert.equal(deliveries, 1);
  } finally { commander.close(); server.close(); }
});

test("HTTP transcription uses the larger bounded body, rejects cross-origin and cancels work when its caller disconnects", { timeout: 5000 }, async () => {
  let hold = false, calls = 0, dir = "", started!: () => void, cancelled!: () => void;
  const running = new Promise<void>((r) => started = r), aborted = new Promise<void>((r) => cancelled = r);
  const voice = new CommanderVoice({ run: async (_bin, args, _timeout, signal) => {
    calls++;
    if (args.includes("-i")) {
      dir = dirname(args.at(-1)!);
      if (hold) {
        started();
        await new Promise<void>((_resolve, reject) => signal.addEventListener("abort", () => { reject(new Error("cancelled synthetic process")); cancelled(); }, { once: true }));
      }
      writeFileSync(args.at(-1)!, Buffer.alloc(32000));
    } else writeFileSync(args[args.indexOf("-of") + 1] + ".txt", "Syntetyczny test HTTP");
  } });
  const commander = new Commander({ bin: null, voice, listAgents: () => [], deliver: async () => { throw new Error("never send"); } });
  const server = await startDockServer(0, { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander }, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`, url = base + "/api/commander/transcribe";
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const body = JSON.stringify({ mimeType: "audio/webm", audio: Buffer.alloc(600_000).toString("base64") });
  try {
    assert.equal((await fetch(url, { method: "POST", headers: { ...headers, Origin: "https://example.test" }, body })).status, 403);
    assert.equal(calls, 0);
    assert.equal((await fetch(url, { method: "POST", headers, body: JSON.stringify({ mimeType: "audio/webm", audio: "A".repeat(4 * 1024 * 1024) }) })).status, 413);
    assert.equal(calls, 0);
    const result = await (await fetch(url, { method: "POST", headers, body })).json();
    assert.deepEqual(result, { ok: true, text: "Syntetyczny test HTTP" });
    assert.equal(existsSync(dir), false);
    hold = true;
    const controller = new AbortController();
    const request = fetch(url, { method: "POST", headers, body, signal: controller.signal });
    const rejected = assert.rejects(request, (e: any) => e.name === "AbortError");
    await running;
    assert.equal((await fetch(url, { method: "POST", headers, body })).status, 409);
    controller.abort();
    await rejected; await aborted;
    await new Promise<void>((r) => setImmediate(r));
    assert.equal(existsSync(dir), false);
  } finally { commander.close(); server.close(); }
});

test("HTTP two drafts for different agents: one sent by agentId, the other keeps its text and target and goes out once", async () => {
  const rows = ["p:0:1", "p:0:2"].map((id, i) => {
    const row = buildDockAgent(Date.now(), { id, sid: `session-${i}`, tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
    row.canPrompt = true;
    return row;
  });
  const delivered: { id: string; prompt: string }[] = [];
  const planner = async () => ({ reply: "Two drafts", deliveries: [{ agentId: "p:0:1", prompt: "Draft A text" }, { agentId: "p:0:2", prompt: "Draft B text" }] });
  const commander = new Commander({ bin: null, planner, listAgents: () => rows, deliver: async (id, _sid, prompt) => { delivered.push({ id, prompt }); return { ok: true, message: "synthetic delivery" }; } });
  const server = await startDockServer(0, { listAgents: () => rows, focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander }, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const send = (body: object) => fetch(base + "/api/commander/send", { method: "POST", headers, body: JSON.stringify(body) });
  try {
    const planned = await (await fetch(base + "/api/commander/plan", { method: "POST", headers, body: JSON.stringify({ message: "two things" }) })).json();
    assert.deepEqual(planned.plan.deliveries.map((d: { agentId: string }) => d.agentId), ["p:0:1", "p:0:2"]);
    // B pierwsze, pojedynczo.
    const b = await (await send({ planId: planned.plan.id, agentId: "p:0:2" })).json();
    assert.deepEqual(b.results.map((r: { agentId: string }) => r.agentId), ["p:0:2"]);
    assert.deepEqual(delivered, [{ id: "p:0:2", prompt: "Draft B text" }]);
    // Powrót do A: treść i adresat bez zmian, wychodzi dokładnie raz.
    const a = await (await send({ planId: planned.plan.id, agentId: "p:0:1" })).json();
    assert.equal(a.ok, true);
    assert.deepEqual(delivered, [{ id: "p:0:2", prompt: "Draft B text" }, { id: "p:0:1", prompt: "Draft A text" }]);
    for (const body of [{ planId: planned.plan.id, agentId: "p:0:1" }, { planId: planned.plan.id, agentId: "p:0:2" }, { planId: planned.plan.id }]) {
      assert.equal((await send(body)).status, 409);
    }
    assert.equal(delivered.length, 2);
  } finally { commander.close(); server.close(); }
});

test("HTTP plan ze spawnFor: model zwraca close i watch, a trasa NIC nie wykonuje; ten sam model bez spawnFor wykonuje", async () => {
  const row = buildDockAgent(Date.now(), { id: "p:0:1", sid: "session-one", tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  row.canPrompt = true;
  let executed = 0;
  const projects = [{ id: "p_0123abcd", label: "site", state: "working", open: 1, canSpawn: true }];
  const commander = new Commander({ bin: null, listAgents: () => [row], listProjects: () => projects, deliver: async () => { throw new Error("never send"); },
    planner: async () => ({ reply: "Changelog", deliveries: [], actions: [{ kind: "close", ids: [row.id] }, { kind: "watch", id: row.id, on: true }],
      spawn: { project: "p_0123abcd", prompt: "Write the changelog. Main is editing pricing-page.ts, read its diff first." } }) });
  const server = await startDockServer(0, { listAgents: () => [row], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander,
    commanderActions: async (actions) => { executed += actions.length; return { undo: null, results: [] }; } }, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  try {
    const r = await fetch(base + "/api/commander/plan", { method: "POST", headers, body: JSON.stringify({ message: "Write the changelog", mode: "model", spawnFor: "p_0123abcd" }) });
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.deepEqual([j.plan.deliveries, j.plan.actions], [[], []]);
    assert.equal(j.plan.spawn.prompt, "Write the changelog. Main is editing pricing-page.ts, read its diff first.");
    assert.equal("undo" in j || "actionResults" in j, false);
    assert.equal(executed, 0, "przygotowanie nowego agenta nie wykonuje żadnej akcji");
    // Kontrola czułości: ta sama atrapa bez spawnFor to zwykły planer, który akcje wykonuje od razu.
    const plain = await (await fetch(base + "/api/commander/plan", { method: "POST", headers, body: JSON.stringify({ message: "close it", mode: "model" }) })).json();
    assert.equal(plain.plan.actions.length, 2);
    assert.equal(executed, 2);
  } finally { commander.close(); server.close(); }
});

test("HTTP plan ze spawnFor: agent-klient z innej sesji dostaje 403 i model nie jest pytany; człowiek dostaje plan", async () => {
  const row = buildDockAgent(Date.now(), { id: "p:0:1", sid: "session-one", tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  row.canPrompt = true;
  let asked = 0;
  const projects = [{ id: "p_0123abcd", label: "site", state: "working", open: 1, canSpawn: true }];
  const commander = new Commander({ bin: null, listAgents: () => [row], listProjects: () => projects, deliver: async () => { throw new Error("never send"); },
    planner: async () => { asked++; return { reply: "Changelog", deliveries: [], spawn: { project: "p_0123abcd", prompt: "Write the changelog. Main is editing pricing-page.ts." } }; } });
  const hooks = { listAgents: () => [row], focusAgent: () => "gone" as const, master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const agent = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("agent") });
  const human = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  const body = JSON.stringify({ message: "Write the changelog", mode: "model", spawnFor: "p_0123abcd" });
  const post = (port: number) => fetch(`http://127.0.0.1:${port}/api/commander/plan`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body });
  try {
    const refused = await post(agent.port);
    assert.equal(refused.status, 403);
    assert.deepEqual(await refused.json(), { ok: false, error: "agent-caller" });
    assert.equal(asked, 0, "model nie dostał prośby agenta");
    const ok = await post(human.port);
    assert.equal(ok.status, 200);
    assert.equal((await ok.json()).plan.spawn.prompt, "Write the changelog. Main is editing pricing-page.ts.");
    assert.equal(asked, 1);
  } finally { commander.close(); agent.close(); human.close(); }
});
