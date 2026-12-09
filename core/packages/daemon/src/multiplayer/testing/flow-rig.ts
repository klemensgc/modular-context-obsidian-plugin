/** Test harness for the flow: the core rig (real HTTP, stand-ins for `tailscale serve`, fake clock) plus a flow per
 *  node with a FakeFlowHost, and a pairing helper. */
import type { PeerInfo } from "../../core/peer-guard";
import { MultiplayerFlow } from "../flow";
import { mintHumanApproval, type ApprovalAction } from "../trust-store";
import { FakeFlowHost } from "./fake-flow-host";
import { startRig, type FakeClock, type Node, type Rig, type RigOptions } from "./harness";

export const HUMAN: PeerInfo = { pid: 4242, kind: "human" };
/** The app process itself (the only caller that may raise trust on a sealed core). */
export const APP: PeerInfo = { pid: 4242, kind: "human", supervisor: true };

export interface FlowNode extends Node { flow: MultiplayerFlow; host: FakeFlowHost }
export interface FlowRig { rig: Rig; clock: FakeClock; n: Record<string, FlowNode>; close(): Promise<void> }

export async function startFlowRig(names: string[], base?: number, opts: RigOptions = {}): Promise<FlowRig> {
  const rig = await startRig(names, base, opts);
  const n: Record<string, FlowNode> = {};
  for (const name of names) {
    const node = rig.nodes[name];
    const host = new FakeFlowHost();
    const flow = new MultiplayerFlow(node.core, host, { now: rig.clock.now, tapMs: 0 });
    host.grants = flow.grants;
    await flow.start();
    n[name] = Object.assign(node, { flow, host }); // keeps the live `port` getter
  }
  return { rig, clock: rig.clock, n, close: async () => { for (const x of Object.values(n)) x.flow.stop(); await rig.close(); } };
}

/** Pairs two nodes the way the apps do: a invites, b accepts with the code, and (another person) a compares b's code. */
export async function pairNodes(r: { clock: FakeClock }, a: Node, b: Node): Promise<void> {
  const appr = (act: ApprovalAction, s: string) => mintHumanApproval(APP, act, s, r.clock.now(), { sealed: true })!;
  await a.core.invite(appr("invite", b.address), { address: b.address, displayName: b.name.toUpperCase() });
  const incoming = b.core.trust.list().find((p) => p.address === a.address && p.state === "invited-in")!;
  await b.core.accept(appr("accept", incoming.peerId), incoming.peerId, incoming.keyId!);
  const out = a.core.trust.list().find((p) => p.address === b.address);
  if (out?.state === "unconfirmed") await a.core.confirmPair(appr("confirm-pair", out.peerId), out.peerId, out.keyId!);
}

/** Lets background hand-offs and deliveries settle. */
export async function settle(...nodes: FlowNode[]): Promise<void> {
  const end = Date.now() + 5000;
  while (Date.now() < end) {
    await new Promise((r) => setTimeout(r, 1));
    if (nodes.every((x) => !x.flow.exec.busy && !x.flow.delivery.busy)) return;
  }
}

/** Ticks the sender until its outbound task leaves the queue (a poke may already be sending). */
export async function delivered(from: FlowNode, id: string): Promise<void> {
  for (let i = 0; i < 100; i++) {
    const t = from.core.store.getOutbound(id);
    if (t && t.state !== "queued" && t.state !== "waiting-for-peer" && t.state !== "held") return;
    await from.core.tick();
    await new Promise((r) => setTimeout(r, 5));
  }
}

/** Sender tick + recipient tick until nothing changes (polls are scheduled on the fake clock). */
export async function pump(r: FlowRig, from: FlowNode, ms = 61_000): Promise<void> {
  r.clock.advance(ms);
  for (let i = 0; i < 50 && (from.core.runner as unknown as { busy: boolean }).busy; i++) await new Promise((x) => setTimeout(x, 5));
  await from.core.tick();
  await settle(...Object.values(r.n));
}
