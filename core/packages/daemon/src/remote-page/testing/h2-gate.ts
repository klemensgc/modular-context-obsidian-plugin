/** WP-REMOTE fala 3, stanowisko H2 (plan §15.1): PRAWDZIWA furtka (`RemoteGate` + `RemoteAuthority` + `installPush`)
 *  w procesie, z atrapą rdzenia (stały widok slim) i atrapą nadzorcy, która jak aplikacja co 200 ms odbiera `sync`
 *  (z MAC), nakłada operacje na rekord i odsyła `remote.state` z `ack`. Zgoda/odmowa na „Macu” i przesunięcie
 *  zegara przez osobny port sterujący (tylko 127.0.0.1). Bundlowane esbuildem przez t-remote-page.mjs.
 *
 *  Użycie: node h2-gate.cjs --port 47962 --control 47963   → pierwsza linia stdout: {origin, control, password}. */
import { createServer } from "node:http";
import { createHmac, generateKeyPairSync, randomBytes } from "node:crypto";
import { RemoteAuthority } from "../../remote/authority";
import { RemoteGate } from "../../remote/gate";
import { installPush, pushMessage } from "../../remote/push-planner";
import type { RemoteState } from "../../remote/state-schema";
import type { SlimAgent } from "../../remote/slim";
import { makeState, TEST_PASSWORD } from "../../remote/testing/fixtures";

const arg = (n: string, d: number) => { const i = process.argv.indexOf(n); return i >= 0 ? Number(process.argv[i + 1]) : d; };
const PORT = arg("--port", 47962), CONTROL = arg("--control", 47963);
if (PORT < 47960 || PORT > 47979 || CONTROL < 47960 || CONTROL > 47979) { console.error("porty tylko z puli 47960–47979"); process.exit(2); }
const origin = `http://localhost:${PORT}`;
let offset = 0;
const now = () => Date.now() + offset;

const supKey = randomBytes(32);
const a = new RemoteAuthority({ now });
// Dziennik klas zdarzeń na stderr (bez treści i sekretów — jak dockd.log).
const log = (ev: string, f?: Record<string, unknown>) => { process.stderr.write(`${ev} ${f ? JSON.stringify(f) : ""}\n`); };
const gate = new RemoteGate({ authority: a, port: PORT, now, failDelayMs: 50, log });
a.hello(supKey);

// Rekord „aplikacji” (jak 3B): stan w pamięci atrapy nadzorcy.
const macJwk = generateKeyPairSync("ec", { namedCurve: "prime256v1" }).publicKey.export({ format: "jwk" }) as { x: string; y: string };
const macEcdh = { kty: "EC" as const, crv: "P-256" as const, x: macJwk.x, y: macJwk.y };
const record: RemoteState = makeState({ origin, macEcdh, tailnetOnly: false });
const push = (s: RemoteState) => { a.setState(structuredClone(s)); };
push(record);

const t0 = now();
const agents: SlimAgent[] = [
  { id: "p:1:1", name: "Docs", group: "needs", provider: "claude", where: "Obsidian", project: "docs", line: "Which format should the summary use?", at: t0 - 240_000,
    elapsedMs: null, progress: null, ask: "question", requestId: "req-docs-0001", prompt: "no", promptReason: "pending", canInterrupt: false, queued: 0, followed: true },
  { id: "p:1:3", name: "Deck", group: "done", provider: "claude", where: "Obsidian", project: "deck", line: "Finished: 12 slides exported", at: t0 - 660_000,
    elapsedMs: null, progress: null, ask: null, requestId: null, prompt: "now", promptReason: null, canInterrupt: false, queued: 0, followed: true },
];
const view = () => {
  const counts = { needs: 1, working: 0, done: 1, idle: 0, hidden: 3 };
  return { v: 1 as const, rev: "a1b2c3d4e5f6", now: now(), mac: { id: record.mac.id, name: record.mac.name }, counts, agents, queue: [] };
};
// Atrapa rdzenia: `state.get` zwraca stały widok (długie odpytanie czeka do waitMs albo rozłączenia).
gate.registerKind("state.get", (ctx) => {
  const since = ctx.body.since, wait = Math.min(Number(ctx.body.waitMs) || 0, 25_000);
  if (!since || since !== view().rev || wait <= 0) return { state: view() };
  return new Promise((r) => {
    const t = setTimeout(() => r({ unchanged: true, rev: view().rev }), wait);
    ctx.signal.addEventListener("abort", () => { clearTimeout(t); r({ unchanged: true, rev: view().rev }); });
  });
});
const pushApi = installPush({ gate, authority: a, view: () => ({ agents }), idleMs: () => null, now, tickMs: 1000, log });

// Atrapa nadzorcy: sync co 200 ms, sprawdzenie MAC, nałożenie operacji, ack.
const sent = { sent: 0 };
setInterval(() => {
  const nonce = randomBytes(16).toString("base64url");
  const r = a.syncPayload(nonce, gate.syncStatus(), gate.pendingList());
  if (!r) return;
  const mac = createHmac("sha256", supKey).update(Buffer.from(r.payload, "utf8")).digest("base64url");
  if (mac !== r.mac) { console.error("zły MAC sync"); return; }
  const p = JSON.parse(r.payload) as { ops: Array<Record<string, any>> };
  const fresh = p.ops.filter((o) => o.n > record.ack);
  if (!fresh.length) return;
  for (const o of fresh) {
    if (o.op === "device.add" && !record.devices.some((d) => d.id === o.device.id)) record.devices.push(o.device);
    if (o.op === "device.touch") { const d = record.devices.find((x) => x.id === o.id); if (d) { d.lastSeenAt = o.lastSeenAt; d.seq = Math.max(d.seq, o.seq); } }
    if (o.op === "device.signout") { const d = record.devices.find((x) => x.id === o.id); if (d) d.validAfter = o.validAfter; }
    if (o.op === "passkey.add" && !record.account.passkeys.some((x) => x.id === o.passkey.id)) record.account.passkeys.push(o.passkey);
    if (o.op === "passkey.count") { const x = record.account.passkeys.find((k) => k.id === o.id); if (x) x.signCount = Math.max(x.signCount, o.signCount); }
    if (o.op === "push.vapid") record.push.vapid ??= o.vapid;
    if (o.op === "push.sub") record.push.subs = record.push.subs.filter((x) => x.deviceId !== o.sub.deviceId).concat([o.sub]);
    if (o.op === "push.unsub") record.push.subs = record.push.subs.filter((x) => x.deviceId !== o.deviceId);
    record.ack = Math.max(record.ack, o.n);
  }
  record.rev++;
  push(record);
  sent.sent++;
}, 200).unref();

const ctl = createServer((req, res) => {
  const parts: Buffer[] = [];
  req.on("data", (c) => parts.push(c));
  req.on("end", () => {
    let b: Record<string, any> = {};
    try { b = parts.length ? JSON.parse(Buffer.concat(parts).toString()) : {}; } catch { /* puste */ }
    const out = (o: unknown) => { res.writeHead(200, { "Content-Type": "application/json" }); res.end(JSON.stringify(o)); };
    const url = req.url ?? "";
    if (url === "/__h2/state") {
      return out({ pending: gate.pendingList(), devices: record.devices.map((d) => ({ id: d.id, approvedVia: d.approvedVia, revokedAt: d.revokedAt })),
        passkeys: record.account.passkeys.map((p) => ({ id: p.id, signCount: p.signCount, createdBy: p.createdBy })), ack: record.ack, syncs: sent.sent });
    }
    if (url === "/__h2/approve") {
      const p = gate.pendingList().find((x) => x.id === b.pendingId);
      if (!p) return out({ ok: false });
      record.devices.push({ ...p.device, createdAt: now(), approvedVia: "mac", lastSeenAt: now(), seq: 0, validAfter: 0, revokedAt: null });
      record.rev++;
      push(record);
      return out({ ok: true, words: p.words });
    }
    if (url === "/__h2/deny") return out({ ok: gate.denyPending(String(b.pendingId)) });
    if (url === "/__h2/push") { record.push.enabled = b.enabled === true; record.rev++; push(record); return out({ ok: true }); }
    if (url === "/__h2/push-payload") return out(pushMessage("p:1:1", "Docs", "question"));
    if (url === "/__h2/advance") { offset += Number(b.ms) || 0; return out({ ok: true, offset }); }
    res.writeHead(404); res.end();
  });
});

void gate.settled().then(() => {
  ctl.listen(CONTROL, "127.0.0.1", () => {
    process.stdout.write(JSON.stringify({ origin, control: `http://127.0.0.1:${CONTROL}`, password: TEST_PASSWORD, gate: gate.status }) + "\n");
  });
});
const stop = async () => { pushApi.close(); ctl.close(); await gate.close(); process.exit(0); };
process.on("SIGTERM", () => { void stop(); });
process.on("SIGINT", () => { void stop(); });
