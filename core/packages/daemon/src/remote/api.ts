/** WP-REMOTE (plan §8.2): rodzaje koperty telefonu — `state.get`, `agent.get`, `answer`, `permission`, `prompt`,
 *  `queue.cancel`, `interrupt` — zarejestrowane w furtce (`gate.registerKind`). Rdzeń przez wąskie `RemoteCoreApi`
 *  (`DockCore.remoteApi()`, w procesie, bez HTTP i bez peer guard: tożsamość = sesja konta + podpis urządzenia).
 *
 *  Reguły jak na tablicy (`dock-server.ts` widgetRoute, `/api/interrupt`): nieaktualne pytanie nigdy nie jest
 *  rozstrzygane, `requestId` jest na telefonie obowiązkowy, Allow przy obciętym poleceniu = 409 truncated.
 *  Furtka zamknięta (wyłączenie, stop) → kolejka i długie odpytania kasowane; odwołane urządzenie → jego też. */
import type { DockAgent } from "../core/dock-server";
import type { RemoteCoreApi } from "../dock-core";
import type { RemoteAudit } from "./audit";
import type { RemoteAuthority } from "./authority";
import { RemoteFeed, viewerIdOf, WAIT_MAX_MS } from "./feed";
import { RemoteCallError, type CallContext, type RemoteGate } from "./gate";
import { RemoteQueue } from "./queue";
import { buildAgentDetail, buildSlimState, closeFlags, maskLine, visibleRow, type SlimState } from "./slim";
import { homedir } from "node:os";
import { join } from "node:path";
import { rowPermission } from "../core/mine";
import { BadCursor, historyPage, historyRows } from "./history";
import { CLOSE_ACTIONS_PER_MIN, CLOSE_DONE_MAX, UNDO_ACTIONS_PER_MIN, KeyedWindows, TRANSCRIPT_BUSY_RETRY_MS, TRANSCRIPT_CONCURRENT_DEVICE, TRANSCRIPT_CONCURRENT_GATE, TRANSCRIPT_EXISTS_CACHE_MS,
  TRANSCRIPT_PER_MIN } from "./limits";
import { maskSecrets } from "./secret-mask";
import { phonePeople, readPeople, type PeopleSource } from "./people";
import { PAGE_BYTES_MAX, PAGE_LIMIT_MAX, readItem, readPage, readToolResult, TOOL_USE_ID_RE, type Item } from "./transcript";
import { TranscriptIndex } from "./transcript-index";
import { glaukaState, installGlaukaPhone, phoneCardView } from "./glauka-phone";
import { hasHiddenChars } from "../core/hidden-chars";
import { CursorStale, newBudget, TranscriptFile, TranscriptUnavailable } from "./transcript-reader";
import { AGENT_TURNS } from "../core/agent-verdict";

const ID_RE = /^(p:\d{1,4}:\d{1,7}|c:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127})$/;
const REQUEST_ID_RE = /^[A-Za-z0-9-]{8,160}$/;
const REV_RE = /^[0-9a-f]{12}$/;
const QUEUE_ID_RE = /^q_[0-9a-f]{12}$/;

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface RemoteApiOptions {
  gate: RemoteGate;
  authority: RemoteAuthority;
  core: () => RemoteCoreApi | null;
  /** Prośby od osób (Multiplayer), które czekają na tym Macu; tylko do pokazania, żaden rodzaj koperty ich nie rozstrzyga. */
  people?: PeopleSource;
  audit?: RemoteAudit | null;
  log?: LogFn;
  now?: () => number;
  /** Telefon K1: katalog plików sesji Claude (domyślnie `~/.claude/projects`); testy podają piaskownicę. */
  sessionsRoot?: string;
  /** Tylko testy: wołane wewnątrz czytania transcript.* (trzyma miejsce współbieżności). */
  testReadHold?: () => Promise<void>;
  /** Testy: szybsze zegary. */
  feedTickMs?: number;
  queueTickMs?: number;
}

export interface RemoteApi {
  feed: RemoteFeed;
  queue: RemoteQueue;
  /** Telefon K1: indeks plików sesji (testy sprawdzają kasowanie). */
  index: TranscriptIndex;
  close(): void;
}

/** Rejestruje rodzaje fali 2 w furtce i spina kasowanie z jej cyklem życia. */
export function installRemoteApi(o: RemoteApiOptions): RemoteApi {
  const now = o.now ?? Date.now;
  const log = o.log ?? (() => undefined);
  const core = () => { try { return o.core(); } catch { return null; } };
  const need = (): RemoteCoreApi => {
    const c = core();
    if (!c) throw new RemoteCallError(503, "unavailable");
    return c;
  };

  let feed: RemoteFeed;
  const queue = new RemoteQueue({
    core, now, log, tickMs: o.queueTickMs,
    audit: (r) => o.audit?.write(r),
    onChange: () => feed?.poke(),
  });
  const compute = (deviceId: string): SlimState | null => {
    const c = core();
    const s = o.authority.state;
    if (!c || !s) return null;
    const body = c.agents();
    return buildSlimState({ body, mac: { id: s.mac.id, name: s.mac.name }, queue: queue.items(), deviceId,
      inputStatus: (id) => c.inputStatus(id), historyCount: closedOf(c).length, closeInfo: closeInfoOf(c),
      people: phonePeople(readPeople(o.people), body.now), glauka: glaukaState(c) });
  };
  feed = new RemoteFeed({ compute, lease: (viewerId) => core()?.viewerLease(viewerId, true), now, tickMs: o.feedTickMs });

  const rowOf = (c: RemoteCoreApi, id: unknown): DockAgent => {
    if (typeof id !== "string" || !ID_RE.test(id)) throw new RemoteCallError(400, "bad-request");
    const row = c.agents().agents.find((a) => a.id === id);
    if (!row || !visibleRow(row)) throw new RemoteCallError(404, "unknown");
    return row;
  };
  const lease = (c: RemoteCoreApi, ctx: CallContext) => { try { c.viewerLease(viewerIdOf(ctx.device.id), true); } catch { /* dodatek */ } };
  const widget = async (c: RemoteCoreApi, path: "/api/answer" | "/api/permission", body: Record<string, unknown>, ctx: CallContext) => {
    const r = await c.widget(path, body, ctx.peer);
    if (r.status === 200 && r.body.ok === true) return r.body;
    throw new RemoteCallError(r.status === 200 ? 409 : r.status, errorCode(r.status, r.body.error));
  };

  o.gate.registerKind("state.get", (ctx) => {
    const b = ctx.body;
    if (b.since !== undefined && b.since !== null && (typeof b.since !== "string" || !REV_RE.test(b.since))) throw new RemoteCallError(400, "bad-request");
    if (b.waitMs !== undefined && (typeof b.waitMs !== "number" || !Number.isInteger(b.waitMs) || b.waitMs < 0 || b.waitMs > WAIT_MAX_MS)) {
      throw new RemoteCallError(400, "bad-request");
    }
    return feed.wait({ deviceId: ctx.device.id, since: (b.since as string | undefined) ?? null, waitMs: (b.waitMs as number | undefined) ?? 0, signal: ctx.signal });
  });

  o.gate.registerKind("agent.get", async (ctx) => {
    const c = need();
    const body = c.agents();
    const row = rowOf(c, ctx.body.id);
    const items = queue.items().map(({ deviceId, ...q }) => ({ ...q, mine: deviceId === ctx.device.id }));
    let status = null;
    try { status = c.inputStatus(row.id); } catch { status = null; }
    // Karta Glauki z dysku (bez czytania rozmowy i bez modelu): te same pola co karta na Macu, po masce.
    let card = null;
    try { const g = c.glauka?.() ?? null; card = g ? phoneCardView(await g.card(row.id)) : null; } catch { card = null; }
    return { agent: { ...buildAgentDetail(row, body.now, status, items), transcript: await availability(c, row.id), ...(card ? { card } : {}) } };
  });

  o.gate.registerKind("answer", async (ctx) => {
    const c = need();
    const b = ctx.body;
    if (typeof b.requestId !== "string" || !REQUEST_ID_RE.test(b.requestId)) throw new RemoteCallError(400, "bad-request");
    const given = (["option", "text", "answers"] as const).filter((k) => b[k] !== undefined);
    if (given.length !== 1) throw new RemoteCallError(400, "bad-request");
    if (b.text !== undefined && (typeof b.text !== "string" || !b.text.trim() || b.text.length > 8000)) throw new RemoteCallError(400, "bad-answer");
    const row = rowOf(c, b.id);
    lease(c, ctx);
    const r = row.request;
    if (!r) throw new RemoteCallError(409, "not-waiting");
    if (r.type === "plan") throw new RemoteCallError(409, "plan-in-terminal");
    if (r.type !== "question") throw new RemoteCallError(409, r.id === b.requestId ? "not-a-question" : "changed");
    if (r.id !== b.requestId) throw new RemoteCallError(409, "changed");
    // Odpowiedź z telefonu prowadzi dalej turę sesji: polecenie `modularos` z tej tury dostaje odmowę (obca tura).
    // Znacznik przed rozstrzygnięciem: agent może sięgnąć po polecenie, zanim to wywołanie wróci.
    if (row.sessionId) AGENT_TURNS.markAllow(row.sessionId);
    await widget(c, "/api/answer", { id: row.id, requestId: b.requestId, [given[0]]: b[given[0]] }, ctx);
    return { via: "decision" };
  });

  o.gate.registerKind("permission", async (ctx) => {
    const c = need();
    const b = ctx.body;
    if (typeof b.requestId !== "string" || !REQUEST_ID_RE.test(b.requestId) || typeof b.allow !== "boolean") throw new RemoteCallError(400, "bad-request");
    const row = rowOf(c, b.id);
    lease(c, ctx);
    const r = row.request;
    if (!r) throw new RemoteCallError(409, "not-waiting");
    if (r.type === "plan") throw new RemoteCallError(409, "plan-in-terminal");
    if (r.type !== "permission") throw new RemoteCallError(409, r.id === b.requestId ? "not-waiting" : "changed");
    if (r.id !== b.requestId) throw new RemoteCallError(409, "changed");
    // Z12: Allow na polecenie, którego telefon nie widzi w całości, jest zablokowane także tutaj.
    if (b.allow && row.permission?.truncated) throw new RemoteCallError(409, "truncated");
    // Telefon K1 (§5): polecenie z silnym sekretem — telefon go nie widzi w całości, więc go nie zatwierdza. Deny działa.
    if (b.allow && strongSecret(row)) throw new RemoteCallError(409, "masked");
    // Allow z telefonu: reszta tej tury jest obca dla polecenia `modularos`, aż człowiek wpisze prompt na tym Macu.
    // Znacznik przed rozstrzygnięciem: agent może sięgnąć po polecenie, zanim to wywołanie wróci.
    if (b.allow && row.sessionId) AGENT_TURNS.markAllow(row.sessionId);
    await widget(c, "/api/permission", { id: row.id, requestId: b.requestId, allow: b.allow }, ctx);
    return { via: "decision", allow: b.allow };
  });

  o.gate.registerKind("prompt", async (ctx) => {
    const c = need();
    const b = ctx.body;
    const row = rowOf(c, b.id);
    return queue.submit({ deviceId: ctx.device.id, id: row.id, text: b.text, clientId: b.clientId, peer: ctx.peer });
  });

  o.gate.registerKind("queue.cancel", (ctx) => {
    const id = ctx.body.queueId;
    if (typeof id !== "string" || !QUEUE_ID_RE.test(id)) throw new RemoteCallError(400, "bad-request");
    return queue.cancel(id);
  });

  o.gate.registerKind("interrupt", async (ctx) => {
    const c = need();
    const row = rowOf(c, ctx.body.id);
    const r = await c.interrupt(row.id, ctx.peer);
    if (r.ok) return { key: "esc" };
    if (r.error === "unknown-agent") throw new RemoteCallError(404, "unknown");
    if (r.error === "not-working" || r.error === "no-terminal" || r.error === "busy") throw new RemoteCallError(409, r.error);
    throw new RemoteCallError(502, "host-error");
  });

  // ── Telefon, etap I: Hide, Close, „Close all done”, Undo (kontrakt §9) ──
  const closeRate = new KeyedWindows(CLOSE_ACTIONS_PER_MIN, 60_000);
  /** closeId → urządzenie, które zamykało (cofa tylko ono). */
  const closeOwners = new Map<string, { device: string; at: number }>();
  const takeClose = (ctx: CallContext) => {
    const w = closeRate.get(ctx.device.id);
    const wait = w.retryAfter(now());
    if (wait > 0) throw new RemoteCallError(429, "rate-limited", { retryAfterMs: wait });
    w.add(now());
  };
  // Cofnięcia (`unhide`, `close.undo`) mają osobne, luźne okno: w normalnym użyciu zawsze przechodzą,
  // ale pętla z jednego urządzenia nie zapcha dziennika audytu.
  const undoRate = new KeyedWindows(UNDO_ACTIONS_PER_MIN, 60_000);
  const takeUndo = (ctx: CallContext) => {
    const w = undoRate.get(ctx.device.id);
    const wait = w.retryAfter(now());
    if (wait > 0) throw new RemoteCallError(429, "rate-limited", { retryAfterMs: wait });
    w.add(now());
  };
  const auditClose = (ev: "close" | "hide", ctx: CallContext, kind: string, row: string | null, outcome: string, reason: string | null, len: number) =>
    o.audit?.write({ ts: now(), ev, device: ctx.device.id, kind, row, outcome, reason, len });
  const remember = (closeId: string, ctx: CallContext, at: number) => {
    for (const [k, v] of closeOwners) if (v.at < now() - 60_000) closeOwners.delete(k);
    if (closeOwners.size > 256) closeOwners.delete(closeOwners.keys().next().value!);
    closeOwners.set(closeId, { device: ctx.device.id, at });
  };
  const closeCode = (status: number, error: string): RemoteCallError => {
    if (error === "needs-confirm") return new RemoteCallError(409, "needs-confirm");
    if (error === "no-process") return new RemoteCallError(404, "no-process");
    if (status === 503) return new RemoteCallError(503, "unavailable");
    return new RemoteCallError(status >= 400 && status < 500 ? status : 502, status === 404 ? "no-process" : "unavailable");
  };
  const withAudit = async <T>(ev: "close" | "hide", ctx: CallContext, k: string, row: string | null, fn: () => Promise<T> | T, len = 1): Promise<T> => {
    try {
      const out = await fn();
      auditClose(ev, ctx, k, row, "ok", null, (out as { ids?: string[] })?.ids?.length ?? len);
      return out;
    } catch (e) {
      if (e instanceof RemoteCallError) auditClose(ev, ctx, k, row, "refused", e.code, len);
      throw e;
    }
  };

  o.gate.registerKind("hide", (ctx) => withAudit("hide", ctx, "hide", typeof ctx.body.id === "string" && ID_RE.test(ctx.body.id) ? ctx.body.id : null, async () => {
    const c = need();
    takeClose(ctx);
    const row = rowOf(c, ctx.body.id);
    if (!c.dismiss) throw new RemoteCallError(503, "unavailable");
    if (row.group === "working") throw new RemoteCallError(409, "working");
    if (row.group === "needs") throw new RemoteCallError(409, "needs-you");
    if (row.followed === true || row.watched === true) throw new RemoteCallError(409, "followed");
    if (!row.sessionId) throw new RemoteCallError(409, "cant-hide");
    const r = await c.dismiss(row.id, ctx.peer);
    if (!r.ok) {
      if (r.error === "pinned") throw new RemoteCallError(409, "followed");
      if (r.error === "working") throw new RemoteCallError(409, "working");
      if (r.error === "no-session") throw new RemoteCallError(409, "cant-hide");
      if (r.status === 404) throw new RemoteCallError(404, "unknown");
      throw new RemoteCallError(503, "unavailable");
    }
    feed.poke();
    return { tidied: true };
  }));

  o.gate.registerKind("unhide", (ctx) => withAudit("hide", ctx, "unhide", null, () => {
    const c = need();
    takeUndo(ctx);
    const row = rowOf(c, ctx.body.id);
    if (!c.undismiss) throw new RemoteCallError(503, "unavailable");
    c.undismiss(row.id);
    feed.poke();
    return { tidied: false };
  }));

  o.gate.registerKind("close", (ctx) => withAudit("close", ctx, "close", typeof ctx.body.id === "string" && ID_RE.test(ctx.body.id) ? ctx.body.id : null, async () => {
    const c = need();
    const b = ctx.body;
    if (b.confirm !== undefined && b.confirm !== true) throw new RemoteCallError(400, "bad-request");
    takeClose(ctx);
    const row = rowOf(c, b.id);
    if (!c.close) throw new RemoteCallError(503, "unavailable");
    if (row.provider === "codex") throw new RemoteCallError(409, "unsupported");
    const f = closeFlags(row, closeInfoOf(c));
    if (closeInfoOf(c).closing.has(row.id)) throw new RemoteCallError(409, "already-closing");
    if (!f.canClose) throw new RemoteCallError(404, "no-process");
    // Pracujący i czekający na właściciela: tylko z potwierdzeniem (stan z chwili żądania).
    if ((row.group === "working" || row.group === "needs") && b.confirm !== true) throw new RemoteCallError(409, "needs-confirm");
    const r = await c.close([row.id], { confirm: b.confirm === true }, ctx.peer);
    if (!r.ok) throw closeCode(r.status, r.error);
    if (!r.closing) throw new RemoteCallError(404, "no-process");
    remember(r.closing.closeId, ctx, r.closing.at);
    feed.poke();
    return { closeId: r.closing.closeId, at: r.closing.at, ids: r.closing.ids };
  }));

  o.gate.registerKind("close.done", (ctx) => withAudit("close", ctx, "close.done", null, async () => {
    const c = need();
    takeClose(ctx);
    if (!c.close) throw new RemoteCallError(503, "unavailable");
    const info = closeInfoOf(c);
    const ids = c.agents().agents
      .filter((a) => !a.closed && visibleRow(a) && a.group === "done" && !(a.followed === true || a.watched === true) && closeFlags(a, info).canClose && !info.tidied.has(a.id))
      .slice(0, CLOSE_DONE_MAX).map((a) => a.id);
    if (!ids.length) throw new RemoteCallError(409, "nothing-to-close");
    const r = await c.close(ids, { partial: true }, ctx.peer);
    if (!r.ok) throw closeCode(r.status, r.error);
    if (!r.closing) throw new RemoteCallError(409, "nothing-to-close");
    remember(r.closing.closeId, ctx, r.closing.at);
    feed.poke();
    return { closeId: r.closing.closeId, at: r.closing.at, ids: r.closing.ids, asked: ids.length };
  }, 0));

  o.gate.registerKind("close.undo", (ctx) => withAudit("close", ctx, "close.undo", null, () => {
    const c = need();
    takeUndo(ctx);
    const id = ctx.body.closeId;
    if (typeof id !== "string" || !/^[0-9a-f-]{8,64}$/i.test(id)) throw new RemoteCallError(400, "bad-request");
    const owner = closeOwners.get(id);
    if (!owner || owner.device !== ctx.device.id || !c.undoClose) throw new RemoteCallError(410, "too-late");
    if (!c.undoClose(id)) throw new RemoteCallError(410, "too-late");
    closeOwners.delete(id);
    feed.poke();
    return { undone: true };
  }, 0));

  // ── Telefon K1: transkrypt i historia (kontrakt §3, §4) ──
  const sessionsRoot = () => o.sessionsRoot ?? join(homedir(), ".claude", "projects");
  const index = new TranscriptIndex(now);
  const rate = new KeyedWindows(TRANSCRIPT_PER_MIN, 60_000);
  const running = new Map<string, Set<AbortController>>();
  let runningAll = 0;
  const exists = new Map<string, { at: number; ok: boolean }>();

  /** Limity, współbieżność i przerwanie (rozłączenie, zamknięcie furtki, odwołanie urządzenia) wokół jednego czytania. */
  const guarded = async <T>(ctx: CallContext, fn: (signal: AbortSignal) => Promise<T>): Promise<T> => {
    const dev = ctx.device.id;
    const w = rate.get(dev);
    const wait = w.retryAfter(now());
    if (wait > 0) throw new RemoteCallError(429, "rate-limited", { retryAfterMs: wait });
    const mine = running.get(dev) ?? new Set<AbortController>();
    if (mine.size >= TRANSCRIPT_CONCURRENT_DEVICE || runningAll >= TRANSCRIPT_CONCURRENT_GATE) {
      throw new RemoteCallError(429, "busy", { retryAfterMs: TRANSCRIPT_BUSY_RETRY_MS });
    }
    w.add(now());
    const ac = new AbortController();
    mine.add(ac); running.set(dev, mine); runningAll++;
    try {
      if (o.testReadHold) await o.testReadHold();
      return await fn(AbortSignal.any([ctx.signal, ac.signal]));
    } finally {
      mine.delete(ac); runningAll--;
      if (!mine.size) running.delete(dev);
    }
  };
  const abortDevice = (dev: string) => { for (const ac of running.get(dev) ?? []) ac.abort(); };

  /** Sesja wiersza żywego (widocznego na telefonie) albo zakończonego z historii; reszta = 404 unknown. */
  const sessionOf = (c: RemoteCoreApi, id: unknown) => {
    if (typeof id !== "string" || !ID_RE.test(id)) throw new RemoteCallError(400, "bad-request");
    const live = c.agents().agents.find((a) => a.id === id && !a.closed);
    if (live && !visibleRow(live)) throw new RemoteCallError(404, "unknown");
    const sf = c.sessionFile?.(id) ?? null;
    if (!sf) throw new RemoteCallError(404, "unknown");
    if (sf.ended && !closedOf(c).some((a) => a.id === id)) throw new RemoteCallError(404, "unknown");
    return sf;
  };
  const openSession = async (c: RemoteCoreApi, id: unknown): Promise<{ file: TranscriptFile; sf: NonNullable<ReturnType<NonNullable<RemoteCoreApi["sessionFile"]>>> }> => {
    const sf = sessionOf(c, id);
    if (sf.provider === "codex") throw unavailable("codex");
    if (!sf.sid || !sf.path) throw unavailable("no-session");
    try { return { file: await TranscriptFile.open(sessionsRoot(), sf.path, sf.sid), sf }; }
    catch (e) { if (e instanceof TranscriptUnavailable) throw unavailable(e.reason); throw e; }
  };
  const availability = async (c: RemoteCoreApi, id: string): Promise<{ available: true } | { available: false; reason: string }> => {
    let sf;
    try { sf = c.sessionFile?.(id) ?? null; } catch { sf = null; }
    if (sf?.provider === "codex") return { available: false, reason: "codex" };
    if (!sf || !sf.sid || !sf.path) return { available: false, reason: "no-session" };
    const hit = exists.get(sf.sid);
    if (hit && now() - hit.at < TRANSCRIPT_EXISTS_CACHE_MS) return hit.ok ? { available: true } : { available: false, reason: "no-file" };
    let ok = false;
    try { const f = await TranscriptFile.open(sessionsRoot(), sf.path, sf.sid); ok = true; await f.close(); } catch { ok = false; }
    if (exists.size > 256) exists.clear();
    exists.set(sf.sid, { at: now(), ok });
    return ok ? { available: true } : { available: false, reason: "no-file" };
  };
  const report = (kind: string, f: Record<string, string | number | boolean | null>) => log("remote.transcript", { kind, ...f });

  o.gate.registerKind("transcript.get", (ctx) => guarded(ctx, async (signal) => {
    const t0 = Date.now();
    const c = need();
    const b = ctx.body;
    if (b.before !== undefined && b.after !== undefined) throw new RemoteCallError(400, "bad-request");
    const limit = b.limit === undefined ? PAGE_LIMIT_MAX : b.limit;
    if (typeof limit !== "number" || !Number.isInteger(limit) || limit < 1 || limit > PAGE_LIMIT_MAX) throw new RemoteCallError(400, "bad-request");
    const { file, sf } = await openSession(c, b.id);
    try {
      const at = async (cur: unknown) => {
        if (cur === undefined) return undefined;
        try {
          const off = await file.offsetOf(cur);
          if (off === null) throw new RemoteCallError(400, "bad-request");
          return off;
        } catch (e) { if (e instanceof CursorStale) throw new RemoteCallError(409, "cursor-stale"); throw e; }
      };
      const before = await at(b.before);
      const after = await at(b.after);
      const page = await readPage(file, { before, after, limit, budget: newBudget(signal) });
      if (signal.aborted) throw new RemoteCallError(503, "unavailable");
      const earlier = page.first === 0 ? 0 : await index.earlier(sf.sid!, file, page.first, signal).catch(() => null);
      const out = {
        session: { id: b.id as string, name: maskLine(sf.name, 60) || "Agent", provider: "claude" as const, ended: sf.ended, endedAt: sf.endedAt },
        items: page.items as Item[], first: file.cursor(page.first), last: file.cursor(page.last), more: page.more,
        earlier: page.more ? earlier : 0,
        ...(page.partial ? { partial: true as const } : {}), ...(page.hidden ? { hidden: page.hidden } : {}),
      };
      // Twarda granica koperty: ciało nigdy nie przekracza 48 KB (najstarsze elementy schodzą na następną stronę).
      while (out.items.length > 1 && Buffer.byteLength(JSON.stringify(out)) > PAGE_BYTES_MAX) {
        out.items = out.items.slice(1);
        out.first = file.cursor(Number(/^o(\d+)/.exec(out.items[0].id)?.[1] ?? 0));
        out.more = true;
      }
      report("transcript.get", { items: out.items.length, bytes: Buffer.byteLength(JSON.stringify(out)), ms: Date.now() - t0, hidden: page.hidden,
        masked: page.masked, partial: page.partial });
      return out;
    } finally { await file.close(); }
  }));

  o.gate.registerKind("transcript.item", (ctx) => guarded(ctx, async (signal) => {
    const t0 = Date.now();
    const c = need();
    const m = typeof ctx.body.item === "string" ? /^o(\d{1,15})(?:\.(\d{1,3}))?$/.exec(ctx.body.item) : null;
    if (!m) throw new RemoteCallError(400, "bad-request");
    const { file } = await openSession(c, ctx.body.id);
    try {
      const r = await readItem(file, Number(m[1]), m[2] ? Number(m[2]) : 0, signal);
      if (!r) throw new RemoteCallError(404, "unknown-item");
      report("transcript.item", { bytes: Buffer.byteLength(r.text), ms: Date.now() - t0, masked: r.masked });
      return { text: r.text, ...(r.cut ? { cut: r.cut } : {}) };
    } finally { await file.close(); }
  }));

  o.gate.registerKind("transcript.tool", (ctx) => guarded(ctx, async (signal) => {
    const t0 = Date.now();
    const c = need();
    const m = typeof ctx.body.ref === "string" ? /^(\d{1,15}):([A-Za-z0-9_-]{1,80})$/.exec(ctx.body.ref) : null;
    if (!m || !TOOL_USE_ID_RE.test(m[2])) throw new RemoteCallError(400, "bad-request");
    const { file } = await openSession(c, ctx.body.id);
    try {
      const r = await readToolResult(file, Number(m[1]), m[2], signal);
      if (!r) throw new RemoteCallError(404, "unknown-item");
      report("transcript.tool", { bytes: Buffer.byteLength(r.output.text), ms: Date.now() - t0, masked: r.masked });
      return r;
    } finally { await file.close(); }
  }));

  o.gate.registerKind("history.get", (ctx) => {
    const c = need();
    try {
      const page = historyPage(closedOf(c), { before: ctx.body.before, limit: ctx.body.limit });
      report("history.get", { items: page.sessions.length });
      return page;
    } catch (e) {
      if (e instanceof BadCursor) throw new RemoteCallError(400, "bad-request");
      throw e;
    }
  });

  // Glauka na telefonie: brief, rozmowa, szkic (W11, II-6 „brief i rozmowa”).
  const glaukaPhone = installGlaukaPhone({ gate: o.gate, core, poke: () => feed.poke(), audit: o.audit, log, now });

  // Cykl życia: zamknięcie furtki kasuje wszystko; odwołanie / wylogowanie urządzenia — jego wpisy i odpytania.
  const offClose = o.gate.onClose(() => { feed.closeAll(); queue.clear(); index.clear(); exists.clear(); glaukaPhone.close(); for (const d of [...running.keys()]) abortDevice(d); });
  let known = new Map<string, { revokedAt: number | null; validAfter: number }>();
  const snapshot = () => {
    const s = o.authority.state;
    const next = new Map<string, { revokedAt: number | null; validAfter: number }>();
    for (const d of s?.devices ?? []) next.set(d.id, { revokedAt: d.revokedAt, validAfter: d.validAfter });
    return next;
  };
  known = snapshot();
  const offAuth = o.authority.onChange(() => {
    const next = snapshot();
    const s = o.authority.state;
    if (!s || !s.enabled) { feed.closeAll(); queue.clear(); index.clear(); for (const d of [...running.keys()]) abortDevice(d); }
    for (const [id, prev] of known) {
      const cur = next.get(id);
      if (!cur || (cur.revokedAt !== null && prev.revokedAt === null)) { feed.dropDevice(id); queue.dropDevice(id); abortDevice(id); index.clear(); }
      else if (cur.validAfter > prev.validAfter) feed.dropDevice(id, "no-session");
    }
    known = next;
  });

  return {
    feed, queue, index,
    close: () => { offClose(); offAuth(); feed.closeAll(); queue.close(); index.clear(); glaukaPhone.close(); for (const d of [...running.keys()]) abortDevice(d); },
  };
}

/** Telefon, etap I: schowane i zamykane; stary rdzeń bez metody = puste zbiory. */
function closeInfoOf(c: RemoteCoreApi): { tidied: Set<string>; closing: Set<string> } {
  try { return c.closeInfo?.() ?? { tidied: new Set(), closing: new Set() }; } catch { return { tidied: new Set(), closing: new Set() }; }
}

/** Zakończone sesje z rejestru, które pokazuje historia (stary rdzeń bez metody = brak). */
function closedOf(c: RemoteCoreApi): DockAgent[] {
  try { return historyRows(c.closedSessions?.() ?? []); } catch { return []; }
}

const unavailable = (reason: string) => new RemoteCallError(409, "transcript-unavailable", { reason });

/** Polecenie albo opis zgody zawiera sekret rozpoznany regułą silną (kontrakt §5) albo znaki niewidoczne: telefon nie
 *  pokazuje całej treści, więc zgoda zostaje na Macu. */
function strongSecret(row: DockAgent): boolean {
  const p = rowPermission(row.request);
  if (!p) return false;
  if (hasHiddenChars(p.command) || (!!p.description && hasHiddenChars(p.description))) return true;
  return maskSecrets(p.command, { weak: false }).strong > 0 || (!!p.description && maskSecrets(p.description, { weak: false }).strong > 0);
}

/** Kody z `local.widget` (teksty trasy HTTP) → kody telefonu z tabeli §8.2. */
function errorCode(status: number, raw: unknown): string {
  const e = typeof raw === "string" ? raw : "";
  if (status === 404) return "unknown";
  if (["changed", "not-waiting", "plan-in-terminal", "not-a-question", "multi-part", "bad-option", "bad-answer", "not-multi", "truncated"].includes(e)) return e;
  if (status === 409) return "changed"; // mostek: „request expired or already answered” i podobne
  if (status === 400) return "bad-request";
  return "unavailable";
}
