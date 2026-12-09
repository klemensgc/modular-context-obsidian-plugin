/** WP-REMOTE fala 4A, stanowisko H2 (plan §15.1): PRAWDZIWA furtka, autorytet, API telefonu (widok, kolejka, akcje),
 *  planista push i audyt — w procesie, nad prawdziwym serwerem tablicy (`startDockServer`, peer guard „human”, żeby
 *  hooki /hook/decide tworzyły pytania) z atrapą reszty rdzenia (`RemoteCoreApi`): skryptowani agenci
 *  Deck (gotowy), Landing (pracujący, Stop turn), Scratch (Codex), Shell (obcy terminal), Notes (Terminal.app
 *  wyłączony), Report (skończony, śledzony), Indexer (agent w tle — ukryty), Archive (bezczynny).
 *
 *  Nadzorca = funkcja `sync()` wołana wprost (bez HTTP: klient z łańcuchem agenta dostaje na /api/remote/sync 403 —
 *  to poprawne), która jak aplikacja sprawdza MAC, nakłada operacje na rekord i odsyła stan z `ack`. Atrapa usługi
 *  push = lokalny serwer na 127.0.0.1 (port z puli), treść odszyfrowywana jak w przeglądarce.
 *
 *  Porty WYŁĄCZNIE z puli 47960–47979, katalogi w /private/tmp. Bundlowane esbuildem przez gate-lab.mjs. */
import { createHmac, generateKeyPairSync, randomBytes } from "node:crypto";
import { createServer, type Server } from "node:http";
import { appendFileSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { startDockServer, type DockAgent, type DockServerHandle, type DockServerHooks } from "../../core/dock-server";
import { PeerGuard, type PeerInfo } from "../../core/peer-guard";
import { SessionStore } from "../../session-store";
import type { RemoteCoreApi } from "../../dock-core";
import type { InputReason, InputResult, InputStatus } from "../../input-service";
import { installRemoteApi, type RemoteApi } from "../api";
import { RemoteAudit } from "../audit";
import { RemoteAuthority } from "../authority";
import { RemoteGate } from "../gate";
import { installPush, type PushApi } from "../push-planner";
import { buildSlimState } from "../slim";
import type { RemoteDevice, RemoteState } from "../state-schema";
import { makeState, TEST_PASSWORD } from "./fixtures";
import { makeSubscription, type TestSubscription } from "./push-mock";
import { hostile, long, rec, sessionPath, small } from "./session-fixtures";

export const POOL_MIN = 47960, POOL_MAX = 47979;
const inPool = (p: number) => Number.isInteger(p) && p >= POOL_MIN && p <= POOL_MAX;

export interface LabOptions { mainPort: number; gatePort: number; pushPort: number; dir: string; tickMs?: number }

interface Scripted { row: DockAgent; ready: InputReason | null }

export interface Lab {
  origin: string; password: string; dir: string; logFile: string; auditDir: string;
  gate: RemoteGate; authority: RemoteAuthority; api: RemoteApi; push: PushApi; server: DockServerHandle;
  record: RemoteState;
  fake: { sent: { id: string; text: string; mode: string }[]; interrupts: string[]; peers: PeerInfo[];
    /** Etap I: wywołania `focus.close` (atrapa — żadnego sygnału), zaplanowane zamknięcia i schowania. */
    closes: { ids: string[]; confirm: boolean; partial: boolean }[]; pending: Map<string, string[]>; tidied: Set<string> };
  pushRequests: { path: string; body: Buffer; at: number }[];
  pushStatus: { code: number };
  subscription(): TestSubscription;
  /** Nadzorca: sync (MAC) → operacje na rekord → nowy remote.state z ack. Zwraca liczbę nałożonych operacji. */
  sync(): number;
  pushRecord(): void;
  approve(pendingId: string): string | null;
  deny(pendingId: string): boolean;
  revoke(deviceId: string): void;
  setEnabled(on: boolean, freshKey?: boolean): Promise<void>;
  advance(ms: number): void;
  idle: { ms: number | null };
  agent(name: string): Scripted;
  setReady(name: string, reason: InputReason | null): void;
  setRow(name: string, patch: Partial<DockAgent>): void;
  decide(body: unknown): Promise<any>;
  hookBody(input: Record<string, unknown>, tool: string, sid: string, cwd?: string): Record<string, unknown>;
  /** TELEFON-K1 (fala 2): agent z ZMYŚLONYM plikiem sesji pod <dir>/home/.claude/projects. Zwraca id wiersza. */
  addTranscriptAgent(name: string, sid: string, kind: "long" | "small" | "hostile", over?: Partial<DockAgent>): { id: string; secrets: string[] };
  /** Dopisuje odpowiedź agenta na końcu pliku sesji (żywa sesja). */
  appendAgentText(name: string, text: string): void;
  /** Zamyka sesję: wiersz znika z listy i trafia do rejestru zakończonych (history.get). */
  closeSession(name: string): void;
  /** Usuwa agenta z listy (sprzątanie po scenariuszach K1). */
  removeAgent(name: string): void;
  stop(): Promise<void>;
}

function row(id: string, name: string, over: Partial<DockAgent>): DockAgent {
  return { id, sessionId: id.startsWith("c:") ? id.slice(2) : undefined, name, glyphSvg: "", group: "idle", kind: "interactive",
    detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1000, elapsedMs: null, inPlugin: false, active: false, workflows: [],
    where: "Obsidian", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, lastActive: Date.now() - 60_000, ...over } as DockAgent;
}

export async function startLab(o: LabOptions): Promise<Lab> {
  for (const p of [o.mainPort, o.gatePort, o.pushPort]) if (!inPool(p)) throw new Error(`port ${p} poza pulą ${POOL_MIN}–${POOL_MAX}`);
  if (!o.dir.startsWith("/private/tmp/")) throw new Error("katalog stanowiska tylko w /private/tmp");
  mkdirSync(o.dir, { recursive: true });
  let offset = 0;
  const now = () => Date.now() + offset;
  const logFile = join(o.dir, "dockd.log");
  const auditDir = join(o.dir, "audit");
  // Dziennik jak dockd.log: tylko klasy zdarzeń i pola z furtki/API (te same funkcje log, co w usłudze).
  const log = (ev: string, f?: Record<string, unknown>) => { appendFileSync(logFile, `${new Date().toISOString()} ${ev}${f ? " " + JSON.stringify(f) : ""}\n`); };

  const scripts = new Map<string, Scripted>();
  const add = (id: string, name: string, ready: InputReason | null, over: Partial<DockAgent>) => scripts.set(name, { row: row(id, name, over), ready });
  add("c:0de0c000-0000-4000-8000-0000000de0c0", "Deck", null, { group: "idle", detail: { kind: "doing", text: "Finished: 12 slides exported" } as DockAgent["detail"] });
  add("c:1a2d1000-0000-4000-8000-0000001a2d10", "Landing", "not-idle", { group: "working", canInterrupt: true, elapsedMs: 42_000,
    detail: { kind: "doing", text: "Rebuilding the hero section" } as DockAgent["detail"], where: "Obsidian" } as Partial<DockAgent>);
  add("c:5c2a7c00-0000-4000-8000-0000005c2a7c", "Scratch", "unsupported", { group: "idle", where: "Codex · Terminal", detail: { kind: "doing", text: "Waiting" } as DockAgent["detail"] });
  add("c:5e11a000-0000-4000-8000-0000005e11a0", "Shell", "unsupported-terminal", { group: "idle", where: "iTerm", detail: { kind: "doing", text: "Waiting" } as DockAgent["detail"] });
  add("c:a07e5000-0000-4000-8000-000000a07e50", "Notes", "terminal-app-disabled", { group: "idle", where: "Terminal · ttys003", detail: { kind: "doing", text: "Waiting" } as DockAgent["detail"] });
  add("c:4e9047a0-0000-4000-8000-0000004e9047", "Report", null, { group: "done", followed: true, detail: { kind: "doing", text: "Report drafted" } as DockAgent["detail"] } as Partial<DockAgent>);
  add("c:1d3e8000-0000-4000-8000-0000001d3e80", "Indexer", "not-idle", { group: "working", kind: "background", detail: { kind: "doing", text: "Indexing" } as DockAgent["detail"] });
  add("c:a3c41000-0000-4000-8000-000000a3c410", "Archive", null, { group: "idle", lastActive: Date.now() - 3600_000, detail: { kind: "doing", text: "Idle" } as DockAgent["detail"] });

  const hooks: DockServerHooks = { listAgents: () => [...scripts.values()].map((s) => ({ ...s.row })), focusAgent: () => "gone",
    master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore() };
  const server = await startDockServer(o.mainPort, hooks, { peerGuard: PeerGuard.fixed("human") });
  const local = server.local!;
  local.viewerLease("lab-viewer-000000000001", true);
  const changes = new Set<() => void>();
  const poke = () => { for (const c of changes) c(); };
  const fake: Lab["fake"] = { sent: [], interrupts: [], peers: [], closes: [], pending: new Map(), tidied: new Set() };
  const byId = (id: string) => [...scripts.values()].find((s) => s.row.id === id) ?? null;
  const projects = join(o.dir, "home", ".claude", "projects");
  mkdirSync(projects, { recursive: true });
  const files = new Map<string, string>();
  const closed: DockAgent[] = [];
  const core: RemoteCoreApi = {
    sessionFile: (id) => {
      const live = byId(id)?.row ?? null;
      const end = live ? null : closed.find((a) => a.id === id) ?? null;
      const r = live ?? end;
      if (!r || !r.sessionId) return null;
      const provider = r.name === "Scratch" ? "codex" : "claude";
      return { provider, sid: r.sessionId, path: provider === "codex" ? null : files.get(r.sessionId) ?? null, ended: !live,
        endedAt: end ? (end as { closedAt?: number }).closedAt ?? null : null, name: r.name };
    },
    closedSessions: () => closed.map((a) => ({ ...a })),
    agents: () => local.agents(),
    widget: (p, b, peer) => { fake.peers.push(peer); return local.widget(p, b, peer); },
    viewerLease: (v, r) => local.viewerLease(v, r),
    inputStatus: (id): InputStatus | null => {
      if (!local.agents().agents.some((a) => a.id === id)) return null;
      const s = byId(id);
      const reason = s ? s.ready : "no-session";
      return { ok: true, id, sid: id.slice(2), agent: s?.row.name === "Scratch" ? "codex" : "claude", phase: null, phaseSrc: null, ready: reason === null, reason,
        target: "obsidian", rev: null, screen: "verified" } as InputStatus;
    },
    send: async (req, peer) => {
      fake.sent.push(req); fake.peers.push(peer);
      const s = byId(req.id);
      // Przejście w `working` zmienia też tekst wiersza (szlif 15: bez „Finished: …” w sekcji Working).
      if (s) { s.row = { ...s.row, group: "working", lastActive: now(), detail: { kind: "doing", text: "Working on your message" } as DockAgent["detail"] }; s.ready = "not-idle"; poke(); }
      return { outcome: "sent", requestId: `rq-${fake.sent.length}` } as InputResult;
    },
    interrupt: async (id, peer) => {
      fake.interrupts.push(id); fake.peers.push(peer);
      const s = byId(id);
      if (s) { s.row = { ...s.row, group: "idle", canInterrupt: false } as DockAgent; s.ready = null; poke(); }
      return { ok: true, key: "esc" };
    },
    // Etap I: atrapa `focus.close` (karencja bez końca: test sprawdza Undo i odmowy; nic nie dostaje sygnału) i księgi `tidy`.
    closeInfo: () => ({ tidied: new Set(fake.tidied), closing: new Set([...fake.pending.values()].flat()) }),
    close: async (ids, opts) => {
      fake.closes.push({ ids: [...ids], confirm: opts.confirm === true, partial: opts.partial === true });
      const ok = ids.filter((id) => { const r = byId(id)?.row; return !!r && (opts.confirm || r.group !== "working"); });
      if (!opts.partial && ok.length !== ids.length) return { ok: false, status: 409, error: "needs-confirm" };
      if (!ok.length) return { ok: true, closing: null, skipped: [] };
      const closeId = randomBytes(16).toString("hex");
      fake.pending.set(closeId, ok); poke();
      return { ok: true, closing: { closeId, ids: ok, at: now() + 5000 }, skipped: [] };
    },
    undoClose: (closeId) => { const had = fake.pending.delete(closeId); if (had) poke(); return had; },
    dismiss: async (id) => { fake.tidied.add(id); poke(); return { ok: true }; },
    undismiss: (id) => { const had = fake.tidied.delete(id); poke(); return had; },
    ownerIdleMs: () => lab.idle.ms,
    onSessionChange: (cb) => { changes.add(cb); return () => { changes.delete(cb); }; },
  };

  const supKey = randomBytes(32);
  const authority = new RemoteAuthority({ now });
  const audit = new RemoteAudit(auditDir, log as never);
  const gate = new RemoteGate({ authority, port: o.gatePort, now, failDelayMs: 50, log: log as never, audit });
  const api = installRemoteApi({ gate, authority, core: () => core, audit, log: log as never, now, feedTickMs: 100, queueTickMs: 200, sessionsRoot: projects });
  const push = installPush({ gate, authority, now, log: log as never, tickMs: o.tickMs ?? 300, idleMs: () => lab.idle.ms,
    view: () => { const s = authority.state; return s ? buildSlimState({ body: core.agents(), mac: { id: s.mac.id, name: s.mac.name }, queue: [], deviceId: "", inputStatus: (id) => core.inputStatus(id) }) : null; } });
  authority.hello(supKey);

  const origin = `http://localhost:${o.gatePort}`;
  const macJwk = generateKeyPairSync("ec", { namedCurve: "prime256v1" }).publicKey.export({ format: "jwk" }) as { x: string; y: string };
  const record: RemoteState = makeState({ origin, macEcdh: { kty: "EC", crv: "P-256", x: macJwk.x, y: macJwk.y }, tailnetOnly: false });
  const pushRecord = () => { record.rev++; authority.setState(structuredClone(record)); };
  pushRecord();
  await gate.settled();

  // Atrapa usługi push (127.0.0.1, port z puli).
  const pushRequests: Lab["pushRequests"] = [];
  const pushStatus = { code: 201 };
  const pushServer: Server = createServer((req, res) => {
    const parts: Buffer[] = [];
    req.on("data", (c) => parts.push(c));
    req.on("end", () => { pushRequests.push({ path: req.url ?? "", body: Buffer.concat(parts), at: Date.now() }); res.writeHead(pushStatus.code); res.end(); });
  });
  await new Promise<void>((r, j) => { pushServer.once("error", j); pushServer.listen(o.pushPort, "127.0.0.1", () => r()); });
  const sub = makeSubscription();

  const sync = (): number => {
    const r = authority.syncPayload(randomBytes(16).toString("base64url"), gate.syncStatus(), gate.pendingList());
    if (!r) return 0;
    const mac = createHmac("sha256", supKey).update(Buffer.from(r.payload, "utf8")).digest("base64url");
    if (mac !== r.mac) throw new Error("zły MAC sync");
    const p = JSON.parse(r.payload) as { ops: Array<Record<string, any>> };
    const fresh = p.ops.filter((x) => x.n > record.ack);
    for (const x of fresh) {
      if (x.op === "device.add" && !record.devices.some((d) => d.id === x.device.id)) record.devices.push(x.device);
      if (x.op === "device.touch") { const d = record.devices.find((q) => q.id === x.id); if (d) { d.lastSeenAt = x.lastSeenAt; d.seq = Math.max(d.seq, x.seq); } }
      if (x.op === "device.signout") { const d = record.devices.find((q) => q.id === x.id); if (d) d.validAfter = x.validAfter; }
      if (x.op === "passkey.add" && !record.account.passkeys.some((q) => q.id === x.passkey.id)) record.account.passkeys.push(x.passkey);
      if (x.op === "passkey.count") { const q = record.account.passkeys.find((k) => k.id === x.id); if (q) q.signCount = Math.max(q.signCount, x.signCount); }
      if (x.op === "push.vapid") record.push.vapid ??= x.vapid;
      if (x.op === "push.sub") record.push.subs = record.push.subs.filter((q) => q.deviceId !== x.sub.deviceId).concat([x.sub]);
      if (x.op === "push.unsub") record.push.subs = record.push.subs.filter((q) => q.deviceId !== x.deviceId);
      if (x.op === "auth.lock") record.account.lock ??= { at: x.at, reason: "too-many-failures" };
      record.ack = Math.max(record.ack, x.n);
    }
    if (fresh.length) pushRecord();
    return fresh.length;
  };
  const syncTimer = setInterval(() => { try { sync(); } catch { /* stan wyłączony */ } }, 200);
  syncTimer.unref();

  const lab: Lab = {
    origin, password: TEST_PASSWORD, dir: o.dir, logFile, auditDir, gate, authority, api, push, server, record, fake, pushRequests, pushStatus,
    subscription: () => sub, sync, pushRecord,
    approve: (pendingId) => {
      const p = gate.pendingList().find((x) => x.id === pendingId);
      if (!p) return null;
      record.devices.push({ ...(p.device as RemoteDevice), createdAt: now(), approvedVia: "mac", lastSeenAt: now(), seq: 0, validAfter: 0, revokedAt: null });
      pushRecord();
      return p.words;
    },
    deny: (pendingId) => gate.denyPending(pendingId),
    revoke: (deviceId) => { sync(); const d = record.devices.find((x) => x.id === deviceId); if (d) d.revokedAt = now(); pushRecord(); },
    setEnabled: async (on, freshKey = false) => {
      if (on && freshKey) record.sessionKey = randomBytes(32).toString("base64url");
      if (!on) sync();
      record.enabled = on;
      pushRecord();
      await gate.settled();
    },
    advance: (ms) => { offset += ms; },
    idle: { ms: 300_000 },
    agent: (name) => { const s = scripts.get(name); if (!s) throw new Error(`brak agenta ${name}`); return s; },
    setReady: (name, reason) => { lab.agent(name).ready = reason; poke(); },
    setRow: (name, patch) => { const s = lab.agent(name); s.row = { ...s.row, ...patch } as DockAgent; poke(); },
    addTranscriptAgent: (name, sid, kind, over = {}) => {
      const cwd = `/Users/test/${name.toLowerCase()}`;
      const h = kind === "hostile" ? hostile() : null;
      const path = sessionPath(projects, cwd, sid);
      mkdirSync(join(path, ".."), { recursive: true });
      writeFileSync(path, h ? h.text : kind === "long" ? long() : small());
      files.set(sid, path);
      add(`c:${sid}`, name, null, { group: "idle", cwd, lastActive: now(), detail: { kind: "doing", text: "Waiting for a prompt" } as DockAgent["detail"], ...over } as Partial<DockAgent>);
      poke();
      return { id: `c:${sid}`, secrets: h ? h.secrets : [] };
    },
    appendAgentText: (name, text) => {
      const s = lab.agent(name);
      const path = files.get(s.row.sessionId!);
      if (!path) throw new Error(`brak pliku sesji ${name}`);
      appendFileSync(path, JSON.stringify(rec.assistant(`msg_live_${now()}`, [rec.text(text)], now())) + "\n");
      s.row = { ...s.row, lastActive: now() } as DockAgent; poke();
    },
    closeSession: (name) => {
      const s = lab.agent(name);
      scripts.delete(name);
      closed.unshift({ ...s.row, group: "idle", closed: true, closedAt: now(), resumable: true } as DockAgent);
      poke();
    },
    removeAgent: (name) => { scripts.delete(name); poke(); },
    decide: (body) => fetch(`http://127.0.0.1:${server.port}/hook/decide`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
      body: JSON.stringify(body) }).then((r) => r.json()),
    hookBody: (tool_input, tool_name, sid, cwd = "/work/Docs") => ({ session_id: sid, hook_event_name: "PermissionRequest", cwd, permission_mode: "default",
      tool_name, tool_input, transcript_path: "/work/t.jsonl", tool_use_id: `toolu_${randomBytes(4).toString("hex")}` }),
    stop: async () => {
      clearInterval(syncTimer);
      api.close(); push.close();
      await gate.close();
      authority.wipe();
      await audit.flush();
      pushServer.closeAllConnections?.();
      await new Promise<void>((r) => pushServer.close(() => r()));
      await server.close();
    },
  };
  return lab;
}
