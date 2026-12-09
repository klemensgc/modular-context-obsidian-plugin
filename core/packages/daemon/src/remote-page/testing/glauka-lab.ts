/** Glauka na telefonie (W11, II-6 „brief i rozmowa”): piaskownica usługi do uprzęży kadrów `t-glauka-tel.mjs`.
 *  W procesie: PRAWDZIWY serwer tablicy, PRAWDZIWY planer Glauki (`Commander`, kolejka szkiców, licznik wywołań) z atrapą
 *  binarki `claude` (nagrane odpowiedzi, sterowane plikiem `mode.json`), PRAWDZIWA furtka z rodzajami koperty telefonu
 *  i strona telefonu z `remote-page`. Dostarczenie do terminala to atrapa (zapisuje adresata i treść). Katalog danych
 *  w /private/tmp, porty z puli 47963–47990, bez żywej usługi, Tailscale i sieci.
 *
 *  Użycie: node glauka-lab.cjs --main 47971 --gate 47972 --control 47973
 *    → pierwsza linia stdout: {origin, control}; POST /lab/mode {prompt?, brief?, say?, ms?}, GET /lab/delivered, POST /lab/stop. */
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { join, resolve } from "node:path";
import { Commander } from "../../core/commander";
import { startDockServer, type DockAgent } from "../../core/dock-server";
import { PeerGuard } from "../../core/peer-guard";
import type { RemoteCoreApi } from "../../dock-core";
import type { InputStatus } from "../../input-service";
import { installRemoteApi } from "../../remote/api";
import { RemoteAuthority } from "../../remote/authority";
import { RemoteGate } from "../../remote/gate";
import { phoneGlauka } from "../../core/glauka-phone-core";
import { makeDeviceKeys, makeState } from "../../remote/testing/fixtures";

const arg = (n: string) => { const i = process.argv.indexOf(n); return i >= 0 ? Number(process.argv[i + 1]) : NaN; };
const ports = { main: arg("--main"), gate: arg("--gate"), control: arg("--control") };
if (Object.values(ports).some((p) => !(p >= 47963 && p <= 47990))) { console.error("porty tylko z puli 47963–47990"); process.exit(2); }
const daemonRoot = resolve(process.env.MC_DAEMON_ROOT ?? process.cwd());

const dir = mkdtempSync("/private/tmp/mo-tel-glauka-lab-");
const js = join(dir, "fake-claude.js");
writeFileSync(js, [
  'const fs = require("node:fs"), path = require("node:path");',
  `const dir = ${JSON.stringify(dir)};`,
  'let input = ""; process.stdin.on("data", (d) => { input += d; });',
  'process.stdin.on("end", () => {',
  '  const m = JSON.parse(fs.readFileSync(path.join(dir, "mode.json"), "utf8"));',
  '  const i = JSON.parse(input);',
  '  const brief = typeof i.agents === "string" && i.agents.startsWith("<<<DATA-");',
  '  fs.appendFileSync(path.join(dir, "calls.log"), (brief ? "brief" : "plan") + "\\n");',
  '  const out = brief ? { text: m.brief }',
  '    : { say: m.say, intent: m.prompt ? "command" : "now", lang: "en", points: m.points || [], suggestions: m.prompt ? [{ kind: "send", delivery: 0 }] : [],',
  '        deliveries: m.prompt ? [{ agentId: m.to, prompt: m.prompt }] : [] };',
  '  setTimeout(() => process.stdout.write(JSON.stringify({ structured_output: out })), m.ms || 0);',
  '});',
].join("\n"));
const bin = join(dir, "claude");
writeFileSync(bin, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
chmodSync(bin, 0o755);
const mode = (m: Record<string, unknown>) => writeFileSync(join(dir, "mode.json"), JSON.stringify(m));
mode({ say: "", brief: "" });

const now = Date.now();
const row = (id: string, name: string, group: string, text: string, ago: number): DockAgent => ({ id, sessionId: id.slice(2), name, glyphSvg: "", group, kind: "interactive",
  detail: { kind: group === "working" ? "doing" : group === "done" ? "done" : "idle", text }, meta: "", certainty: null, ageMs: ago, elapsedMs: group === "working" ? ago : null,
  inPlugin: false, active: false, workflows: [], where: "Terminal · ttys004", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
  lastActive: now - ago, canPrompt: group !== "working", provider: "claude", project: { id: "p1", label: name.toLowerCase() } }) as unknown as DockAgent;
const LANDING = "c:1a2d1000-0000-4000-8000-0000001a2d10", DECK = "c:dec00000-0000-4000-8000-00000000dec0", REPORT = "c:7e9a0000-0000-4000-8000-000000007e9a";
const rows = [row(LANDING, "Landing", "working", "Rebuilding the hero section", 42_000), row(DECK, "Deck", "idle", "Charts on slide 7 updated", 3 * 60_000),
  row(REPORT, "Report", "done", "Report drafted · 14 pages", 60_000)];
const CARDS: Record<string, Record<string, unknown>> = {
  [DECK]: { topic: "Slide 7 charts", goal: "Make the charts on slide 7 readable at a glance", done: ["Fixed the axis labels", "Moved the legend under the chart"], now: "Waiting for a prompt", wants: "", at: now - 3 * 60_000 },
  [REPORT]: { topic: "Quarterly report", goal: "Draft the quarterly report from the notes", done: ["Drafted 14 pages"], now: "Done", wants: "", at: now - 60_000 },
  [LANDING]: { topic: "Hero section", goal: "Rebuild the hero section with the new copy", done: ["New headline in place"], now: "Rebuilding the hero section", wants: "", at: now - 2 * 60_000 },
};
const delivered: { agentId: string; prompt: string }[] = [];
const commander = new Commander({
  bin, listAgents: () => rows.map((r) => ({ ...r })), galleryHome: dir, promptSources: { claudeDir: join(dir, "claude-home"), codexDir: join(dir, "codex-home") },
  deliver: async (agentId, _sid, prompt) => { delivered.push({ agentId, prompt }); return { ok: true, message: "ok" }; },
  glauka: { readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true, journalDir: join(dir, "journal") },
});

async function main() {
  const hooks = { listAgents: () => rows.map((r) => ({ ...r })), focusAgent: () => "gone" as const, master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(ports.main, hooks as never, { peerGuard: PeerGuard.fixed("human") });
  const local = server.local!;
  local.viewerLease("lab-viewer-000000000001", true);
  const core: RemoteCoreApi = {
    agents: () => local.agents(), widget: (p, b, peer) => local.widget(p, b, peer), viewerLease: (v, r) => local.viewerLease(v, r),
    inputStatus: (id): InputStatus | null => { const a = rows.find((x) => x.id === id); const ready = !!a && a.group !== "working";
      return { ok: true, id, sid: id.slice(2), agent: "claude", phase: null, phaseSrc: null, ready, reason: ready ? null : "not-idle", target: "obsidian", rev: null, screen: "verified" }; },
    send: async () => ({ outcome: "sent", requestId: "rq-lab" }) as never, interrupt: async () => ({ ok: true, key: "esc" }), ownerIdleMs: () => null, onSessionChange: () => () => undefined,
    glauka: () => phoneGlauka(commander, { decorate: (r) => local.decorate!(r), card: async (id) => ({ status: 200, body: { ok: true,
      card: { id: "w_00000001", state: "fresh", behind: 0, resumesAt: null, limit: null, card: CARDS[id] ?? null } } }) }),
  };
  const origin = `http://localhost:${ports.gate}`;
  const authority = new RemoteAuthority();
  let sheet: Buffer | null = null;
  try { sheet = readFileSync(join(daemonRoot, "../../../apps/macos/Resources/Pets/glauka/spritesheet.webp")); } catch { sheet = null; }
  const gate = new RemoteGate({ authority, port: ports.gate, failDelayMs: 50, petSheet: (max) => (sheet && sheet.length <= max ? sheet : null) });
  const api = installRemoteApi({ gate, authority, core: () => core, feedTickMs: 200 });
  const mac = await makeDeviceKeys();
  authority.hello(Buffer.alloc(32, 7));
  authority.setState({ ...makeState({ origin, macEcdh: mac.ecdhPub }), tailnetOnly: false });
  await gate.settled();
  const stop = async () => { api.close(); await gate.close(); server.close(); commander.close(); rmSync(dir, { recursive: true, force: true }); process.exit(0); };
  const control = createServer((req, res) => {
    const parts: Buffer[] = [];
    req.on("data", (c) => parts.push(c));
    req.on("end", () => {
      const send = (o: unknown) => { res.writeHead(200, { "Content-Type": "application/json" }); res.end(JSON.stringify(o)); };
      if (req.method === "POST" && req.url === "/lab/mode") { mode(JSON.parse(Buffer.concat(parts).toString("utf8") || "{}")); return send({ ok: true }); }
      if (req.method === "GET" && req.url === "/lab/delivered") return send({ delivered, calls: (() => { try { return readFileSync(join(dir, "calls.log"), "utf8").trim().split("\n").filter(Boolean); } catch { return []; } })() });
      if (req.method === "POST" && req.url === "/lab/stop") { send({ ok: true }); void stop(); return; }
      res.writeHead(404); res.end();
    });
  });
  await new Promise<void>((r) => control.listen(ports.control, "127.0.0.1", () => r()));
  process.stdout.write(JSON.stringify({ origin, control: `http://127.0.0.1:${ports.control}`, deck: DECK }) + "\n");
  // Uprząż trzyma rurę stdin: jej koniec (uprząż padła albo skończyła) zatrzymuje piaskownicę.
  process.stdin.on("end", () => void stop());
  process.stdin.resume();
  process.on("SIGTERM", () => void stop());
  process.on("SIGINT", () => void stop());
}
void main().catch((e) => { console.error(String(e)); rmSync(dir, { recursive: true, force: true }); process.exit(1); });
