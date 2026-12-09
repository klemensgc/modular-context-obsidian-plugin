/** A draft of an answer through the real service composition: DockCore (with the real board server) gives
 *  `FlowHost.draft()`, `boardFlowHost` forwards it, and Sam's flow writes the draft with a stand-in `claude` (a shell
 *  script in a temporary folder, never the real binary). Checks: the board rows and the bottom of each terminal screen
 *  reach the executor; past prompts only with the person's consent (without it the Recent window is never asked and
 *  the draft says `limited`); no agents gives `no-agents`; no binary gives `runner-missing`. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { DraftSource } from "./host";
import { DOCK_SID_A, DOCK_SID_B, startDraftDock, type DraftDock } from "./testing/draft-dock";
import { delivered, pairNodes } from "./testing/flow-rig";
import { localApi, peerAt, startPeopleRig, type Api, type PeopleRig } from "./testing/people";

async function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const srv = createServer();
    srv.once("error", reject);
    srv.listen(0, "127.0.0.1", () => { const port = (srv.address() as { port: number }).port; srv.close(() => resolve(port)); });
  });
}

/** A stand-in executor that records its stdin next to itself and answers one sentence. */
function fakeClaude(): { dir: string; bin: string; stdin: () => string; close(): void } {
  const dir = mkdtempSync(join(tmpdir(), "mp-draft-host-"));
  const bin = join(dir, "claude");
  writeFileSync(bin, `#!/bin/sh\ncat > "${dir}/stdin.txt"\nprintf '%s' '{"type":"result","structured_output":{"text":"Sam works on the billing export."}}'\n`);
  chmodSync(bin, 0o755);
  return { dir, bin, stdin: () => readFileSync(join(dir, "stdin.txt"), "utf8"), close: () => rmSync(dir, { recursive: true, force: true }) };
}

interface Ctx { r: PeopleRig; api: Api; dock: DraftDock; fake: ReturnType<typeof fakeClaude>; id: string }

async function setup(opts: { agents?: boolean; bin?: boolean } = {}): Promise<Ctx> {
  const fake = fakeClaude();
  const dock = await startDraftDock({ port: await freePort(), bin: opts.bin === false ? null : fake.bin, agents: opts.agents, sessionsRoot: fake.dir });
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  await pairNodes(r, n, s);
  // Sam's flow takes the draft sources from the service's own composition, as the daemon wires it.
  (s.host as unknown as { draft: () => DraftSource | null }).draft = dock.draft;
  const api = await localApi(r, s);
  const t = await n.core.createOutbound({ peerId: peerAt(n, s).peerId, kind: "ask-person", quote: "What is Sam working on?", attachment: null, returnTo: null });
  await delivered(n, t.id);
  const id = s.core.store.listInbound().find((x) => x.state === "received")!.id;
  return { r, api, dock, fake, id };
}

async function close(c: Ctx): Promise<void> {
  await c.api.close();
  await c.r.close();
  c.dock.stop();
  c.fake.close();
}

async function draft(c: Ctx): Promise<any> {
  const h = (await c.api.call("GET", `inbox/${c.id}`)).json.card.contentHash;
  const st = await c.api.call("POST", `inbox/${c.id}/draft`, { contentHash: h });
  assert.equal(st.status, 200, JSON.stringify(st.json));
  const end = Date.now() + 15_000;
  for (;;) {
    const v = await c.api.call("GET", `inbox/${c.id}/draft`);
    if (v.json.draft.state !== "drafting") return v.json.draft;
    if (Date.now() > end) assert.fail("draft never ended");
    await new Promise((res) => setTimeout(res, 20));
  }
}

test("real host: the draft reads the board's agents and screens; without consent the Recent window is never asked (limited)", async () => {
  const c = await setup();
  try {
    const d = await draft(c);
    assert.deepEqual([d.state, d.error, d.limited, d.agentsRead], ["ready", null, true, 2]);
    assert.equal(d.text, "Sam works on the billing export.");
    const stdin = c.fake.stdin();
    assert.ok(stdin.includes("SCREEN-A all tests green") && stdin.includes("SCREEN-B build done"), "the bottom of each screen");
    assert.ok(stdin.includes("What is Sam working on?"));
    assert.ok(!stdin.includes("PROMPT-"), "no prompt without consent");
    // The consent was asked (a window of 0, no file read); the prompts themselves never were.
    const calls = c.dock.lab.calls;
    assert.ok(calls.length >= 1 && calls.every((x) => x.n === 0), JSON.stringify(calls));
    // With the consent: the prompts of each agent, oldest first, and the draft is no longer limited.
    c.dock.lab.consent = true;
    calls.length = 0;
    const e = await draft(c);
    assert.deepEqual([e.state, e.limited, e.agentsRead], ["ready", false, 2]);
    const with_ = c.fake.stdin();
    assert.ok(with_.indexOf("PROMPT-A1") >= 0 && with_.indexOf("PROMPT-A1") < with_.indexOf("PROMPT-A2"), "oldest first");
    assert.ok(with_.includes("PROMPT-B1"));
    assert.equal(calls.filter((x) => x.n === 100).length, 1, "the Recent window is read once per draft");
  } finally { await close(c); }
});

test("real host: no agents on the board gives no-agents; no Claude Code binary gives runner-missing", async () => {
  const empty = await setup({ agents: false });
  try {
    const d = await draft(empty);
    assert.deepEqual([d.state, d.error], ["failed", "no-agents"]);
  } finally { await close(empty); }
  const nobin = await setup({ bin: false });
  try {
    const d = await draft(nobin);
    assert.deepEqual([d.state, d.error], ["failed", "runner-missing"]);
    assert.equal(nobin.dock.lab.calls.length, 0, "nothing read without an executor");
  } finally { await close(nobin); }
});

/** A session that works for someone else, as approval (another person's agent request) or control (a prompt from
 *  another Mac of ours) leaves it: a copy of the delivered request with the session in `agentSid`. */
function foreignRow(c: Ctx, sid: string, kind: "ask-agent" | "own-prompt", n: number): void {
  const s = c.r.n.s;
  const b = s.core.store.getInbound(c.id)!;
  const now = c.r.clock.now();
  s.core.store.createInbound({ ...b, id: `mpt_${String(n).padStart(24, "0")}`, messageId: `${b.messageId}-${n}`, senderTaskId: `${b.senderTaskId}-${n}`,
    kind, state: "working", agentSid: sid, allowedAt: now, workingAt: now, decideBy: now + 3_600_000 });
}

test("real host: a session on another person's request or controlled by another Mac never reaches the executor; only such sessions give no-agents", async () => {
  const c = await setup();
  try {
    c.dock.lab.consent = true;
    foreignRow(c, DOCK_SID_A, "ask-agent", 801);
    assert.ok(c.r.n.s.flow.originOf(DOCK_SID_A));
    const d = await draft(c);
    assert.deepEqual([d.state, d.agentsRead], ["ready", 1]);
    const stdin = c.fake.stdin();
    for (const leak of ["SCREEN-A", "PROMPT-A1", "PROMPT-A2"]) assert.ok(!stdin.includes(leak), `no ${leak}`);
    // The project of the foreign session: its folder name never reaches the executor.
    const rowA = c.dock.draft()!.agents!().find((x) => x.sid === DOCK_SID_A)!;
    if (rowA.project && rowA.project !== "site") assert.ok(!stdin.includes(rowA.project), "no project of the foreign session");
    assert.ok(stdin.includes("SCREEN-B build done") && stdin.includes("PROMPT-B1"), "the own session is read");
    foreignRow(c, DOCK_SID_B, "own-prompt", 802);
    assert.ok(c.r.n.s.flow.controlOf(DOCK_SID_B));
    writeFileSync(join(c.fake.dir, "stdin.txt"), "");
    c.dock.lab.calls.length = 0;
    const e = await draft(c);
    assert.deepEqual([e.state, e.error, e.agentsRead], ["failed", "no-agents", 0]);
    assert.equal(c.fake.stdin(), "", "the executor never ran");
    assert.ok(c.dock.lab.calls.every((x) => x.n !== 100), "no prompt window read");
  } finally { await close(c); }
});
