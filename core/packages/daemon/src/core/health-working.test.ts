/** GET /api/health → `working`: prace Glauki w toku, które przerwie zatrzymanie usługi (aplikacja pyta przy Quit).
 *  Prawdziwy Commander z atrapami modelu (bramki), serwer w procesie na porcie 0, zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { CommanderVoice, commanderPcmToWav } from "./commander-voice";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { buildDockAgent } from "./dock-model";
import { PeerGuard } from "./peer-guard";
import { rmTemp } from "../testing/rm-temp";

function rig() {
  const root = mkdtempSync(join(tmpdir(), "mo-health-working-"));
  const row = buildDockAgent(Date.now(), { id: "p:0:3", sid: "s-3", tr: null, workflows: [], cwd: "/tmp", vaultPath: "/tmp", seenAt: 0, where: "test" });
  row.canPrompt = true;
  row.name = "Invoices";
  let openPlan!: () => void, openDraft!: () => void, openVoice!: () => void;
  const planGate = new Promise<void>((r) => { openPlan = r; });
  const draftGate = new Promise<void>((r) => { openDraft = r; });
  const voiceGate = new Promise<void>((r) => { openVoice = r; });
  const voice = new CommanderVoice({ run: async (_bin, args) => {
    await voiceGate;
    if (args.includes("-i")) writeFileSync(args.at(-1)!, Buffer.alloc(32000));
    else writeFileSync(args[args.indexOf("-of") + 1] + ".txt", "Hello.");
  } });
  const commander = new Commander({ bin: null, voice, listAgents: () => [row], deliver: async () => ({ ok: false, message: "never" }),
    glaukaDrafter: async () => { await draftGate; return { say: "Asks Invoices to fix VAT.", prompt: "Fix the VAT rounding.", to: "p:0:3", lang: "en" }; },
    glaukaPlanner: async () => { await planGate; return { say: "Invoices is idle.", points: [], suggestions: [], deliveries: [], refs: [], intent: "status" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  const hooks: DockServerHooks = { listAgents: () => [row], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  return { root, commander, hooks, voice, openPlan, openDraft, openVoice };
}

const tick = () => new Promise((r) => setTimeout(r, 10));

test("/api/health: working = 0 w spoczynku, 1 przy odpowiedzi Glauki, 1 przy szkicu, 1 przy transkrypcji; po końcu znowu 0", async () => {
  const r = rig();
  const server = await startDockServer(0, r.hooks, { peerGuard: PeerGuard.fixed("human") });
  const health = async () => (await (await fetch(`http://127.0.0.1:${server.port}/api/health`)).json()) as Record<string, unknown>;
  try {
    const idle = await health();
    assert.equal(idle.working, 0, "nic w toku");
    assert.equal(idle.ok, true);

    const plan = r.commander.plan({ persona: "glauka", message: "What is Invoices doing?" }).then(() => "done", () => "done");
    await tick();
    assert.equal((await health()).working, 1, "odpowiedź Glauki w toku");
    r.openPlan();
    await plan;
    assert.equal((await health()).working, 0, "po odpowiedzi");

    const draft = r.commander.glaukaRoute("/api/glauka/draft", { message: "Tell Invoices to fix VAT rounding" });
    await tick();
    assert.equal((await health()).working, 1, "szkic w toku");
    r.openDraft();
    assert.equal((await draft).status, 200);
    assert.equal((await health()).working, 0, "po szkicu");

    const wav = { mimeType: "audio/wav", audio: commanderPcmToWav(Buffer.alloc(6400)).toString("base64") };
    const heard = r.voice.transcribe(wav).then(() => "done", () => "done");
    await tick();
    assert.equal((await health()).working, 1, "transkrypcja w toku");
    r.openVoice();
    await heard;
    assert.equal((await health()).working, 0, "po transkrypcji");

    r.commander.close();
    assert.equal((await health()).working, 0, "zatrzymany commander niczego nie liczy");
  } finally { r.commander.close(); server.close(); rmTemp(r.root); }
});

test("/api/health bez commandera: bez pola working (stary kształt), reszta odpowiedzi bez zmian", async () => {
  const r = rig();
  const { commander: _c, ...rest } = r.hooks;
  const server = await startDockServer(0, rest as DockServerHooks, { peerGuard: PeerGuard.fixed("human") });
  try {
    const h = (await (await fetch(`http://127.0.0.1:${server.port}/api/health`)).json()) as Record<string, unknown>;
    assert.equal(h.ok, true);
    assert.equal("working" in h, false);
  } finally { r.commander.close(); server.close(); rmTemp(r.root); }
});
