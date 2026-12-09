/** Glauka na telefonie (W11, paczka II-6 w części „brief i rozmowa”): rodzaje koperty furtki.
 *
 *  - `brief.get {since?}` → jeden akapit od Glauki: co się stało od ostatniego otwarcia strony, z kart agentów i archiwum pracy
 *    (te same, z których korzysta Mac). Skrót wejścia równy poprzedniemu = odpowiedź z pamięci (zero wywołań); model
 *    najwyżej raz na `BRIEF_MODEL_EVERY_MS` dla całej furtki; błąd, limit albo zajęta Glauka = brief złożony z kart.
 *  - `glauka.ask {text, conversationId?}` → ta sama droga planera co na Macu (`Commander.plan`, persona Glauki) z
 *    `phone: true`: plików nie czyta, prośba o odczyt pliku albo start agenta dostaje jedno zdanie, że to robi się na
 *    Macu, a prompt z odpowiedzi staje w tej samej kolejce szkiców „jeden naraz” co na Macu.
 *  - `glauka.draft {}` → widoczny szkic (cała treść, adresat, wersja, odcisk).
 *  - `glauka.send {draftId, rev, sig}` → wysyłka dokładnie pokazanej wersji: inny numer wersji albo odcisk = 409
 *    `draft-changed` ze świeżym szkicem, inny szkic = 410 `draft-gone`, szkic, którego strona nie pozwala wysłać (adresat
 *    pracuje albo czeka, zniknął, szkic bez adresata) = 409 `reach`. Sprawdzenie w usłudze przed pierwszym `await`.
 *  - `glauka.discard {draftId, rev, sig}` → odrzucenie pokazanej wersji (ta sama kolejka: następny szkic wchodzi).
 *
 *  Telefon nigdy nie odsyła treści promptu, tylko identyfikator, wersję i odcisk. Każdy tekst wracający na telefon idzie
 *  przez maskę sekretów; szkic, którego treść maska zmienia, telefon pokazuje zamaskowany i nie może go wysłać (409
 *  `masked`, Send zostaje na Macu). Furtka (sesja konta + podpis urządzenia) i limity na urządzenie przed wszystkim. */
import { createHash, randomBytes } from "node:crypto";
import { validCommanderPrompt } from "@mc/shared";
import type { CardView } from "../core/agent-card";
import { CommanderError, CommanderLimitError } from "../core/commander";
import type { RemoteGlauka } from "../core/glauka-phone-core";
import { draftSig, type Draft } from "../core/glauka-draft";
import type { WorkEntry } from "../core/work-archive";
import type { RemoteCoreApi } from "../dock-core";
import type { RemoteAudit } from "./audit";
import { RemoteCallError, type CallContext, type RemoteGate } from "./gate";
import { BRIEF_MODEL_EVERY_MS, BRIEF_PER_MIN, BRIEF_SINCE_MAX_MS, GLAUKA_ASK_PER_MIN, GLAUKA_DRAFT_PER_MIN, GLAUKA_SEND_PER_MIN, KeyedWindows } from "./limits";
import { hasHiddenChars, stripHiddenChars } from "../core/hidden-chars";
import { maskSecrets } from "./secret-mask";
import { maskLine, slimRow, visibleRow } from "./slim";

const DRAFT_ID_RE = /^d_[0-9a-f]{12}$/;
const SIG_RE = /^[0-9a-f]{32}$/;
const CONVERSATION_RE = /^c_[0-9a-f]{12}$/;
const BRIEF_ROWS = 12;
const BRIEF_WORK = 5;

/** Szkic tak, jak widzi go telefon. `sig` liczony z prawdziwej treści; `masked` = treść zawiera sekret, Send tylko na Macu. */
export interface PhoneDraft {
  id: string; rev: number; sig: string; to: { agentId: string; name: string } | null; prompt: string; say: string;
  masked: boolean; canSend: boolean; note: string | null; waiting: number;
}

export function phoneDraftView(d: Draft | null): PhoneDraft | null {
  if (!d) return null;
  const m = maskSecrets(d.prompt);
  const masked = m.hits > 0;
  // Szkic ze znakami niewidocznymi (źródło je usuwa; to obrona w głębi): telefon pokazuje tekst bez nich i nie wysyła.
  const hidden = hasHiddenChars(d.prompt);
  const row = d.to ? d.rows.find((r) => r.agentId === d.to!.agentId) ?? null : null;
  const reach = row?.reach ?? (d.to ? "working" : null);
  const note = masked ? "Part of this prompt is hidden. Send it on your Mac."
    : hidden ? "This prompt has hidden characters. Send it on your Mac."
    : !d.to ? "Pick an agent for this draft on your Mac."
    : reach !== "ok" ? maskLine(row?.reachText ?? "", 200) || null : null;
  return { id: d.id, rev: d.rev, sig: draftSig({ id: d.id, rev: d.rev, agentId: d.to?.agentId ?? null, prompt: d.prompt }),
    to: d.to ? { agentId: d.to.agentId, name: maskLine(d.to.name, 60) || "Agent" } : null,
    prompt: hidden ? stripHiddenChars(m.text) : m.text, say: maskLine(d.say, 200), masked, canSend: !masked && !hidden && !!d.to && reach === "ok", note,
    waiting: d.waiting ?? 0 };
}

/** Karta agenta Glauki na telefonie: pola karty po masce, stan czytania i chwila „as of”. */
export interface PhoneCard { state: string; behind: number; at: number | null; topic: string; goal: string; now: string; done: string[]; asks: string }

export function phoneCardView(v: CardView | null): PhoneCard | null {
  if (!v) return null;
  const c = v.card;
  return { state: v.state, behind: Math.max(0, Math.floor(v.behind || 0)), at: c && typeof c.at === "number" && c.at > 0 ? c.at : null,
    topic: maskLine(c?.topic ?? "", 55), goal: maskLine(c?.goal ?? "", 160), now: maskLine(c?.now ?? "", 160),
    done: (c?.done ?? []).slice(0, 5).map((x) => maskLine(x, 120)).filter(Boolean), asks: maskLine(c?.wants ?? "", 200) };
}

interface BriefItem { id: string; name: string; group: string; line: string; card: PhoneCard | null }
export interface PhoneBrief { text: string; at: number; source: "glauka" | "cards" }

/** Brief złożony z kart, bez modelu: czekający, skończeni, pracujący, zamknięte wpisy archiwum. */
export function cardsBrief(items: readonly BriefItem[], work: readonly WorkEntry[], lang: "pl" | "en"): string {
  const pl = lang === "pl";
  const out: string[] = [];
  const tail = (s: string) => (s ? `: ${s.replace(/[.\s]+$/, "")}` : "");
  for (const a of items.filter((x) => x.group === "needs").slice(0, 2)) out.push(pl ? `${a.name} czeka na Ciebie${tail(a.card?.asks || a.line)}.` : `${a.name} is waiting for you${tail(a.card?.asks || a.line)}.`);
  for (const a of items.filter((x) => x.group === "done").slice(0, 2)) out.push(pl ? `${a.name}: gotowe${tail(a.card?.topic || a.line)}.` : `${a.name} finished${tail(a.card?.topic || a.line)}.`);
  const working = items.filter((x) => x.group === "working");
  if (working.length === 1) out.push(pl ? `${working[0].name} pracuje${tail(working[0].card?.now || working[0].line)}.` : `${working[0].name} is working${tail(working[0].card?.now || working[0].line)}.`);
  else if (working.length > 1) out.push(pl ? `Pracuje ${working.length} agentów.` : `${working.length} agents are working.`);
  const closed = work[0];
  if (closed) out.push(pl ? `Zamknięta sesja: ${maskLine(closed.title, 80)}.` : `Closed session: ${maskLine(closed.title, 80)}.`);
  if (!out.length) return pl ? "Od ostatniego razu nic się nie zmieniło." : "Nothing changed since you last looked.";
  return maskLine(out.join(" "), 400);
}

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface GlaukaPhoneOptions {
  gate: RemoteGate;
  core: () => RemoteCoreApi | null;
  /** Przelicz stan telefonu po zmianie szkicu (długie odpytywanie budzi się od razu). */
  poke: () => void;
  audit?: RemoteAudit | null;
  log?: LogFn;
  now?: () => number;
}

/** Stan Glauki w `state.get`: czy rozmowa działa i odcisk widocznego szkicu (zmiana budzi długie odpytywanie). */
export function glaukaState(c: RemoteCoreApi | null): { talk: boolean; draft: { id: string; rev: number; sig: string } | null } | null {
  const g = safe(() => c?.glauka?.() ?? null, null);
  if (!g) return null;
  return { talk: safe(() => g.ready(), false), draft: safe(() => g.mark(), null) };
}

function safe<T>(fn: () => T, fallback: T): T { try { return fn(); } catch { return fallback; } }

/** Rejestruje rodzaje Glauki w furtce; zwraca sprzątanie (pamięć briefu). */
export function installGlaukaPhone(o: GlaukaPhoneOptions): { close(): void; briefCalls(): number } {
  const now = o.now ?? Date.now;
  const log = o.log ?? (() => undefined);
  const glauka = (): RemoteGlauka => {
    const c = safe(() => o.core(), null);
    if (!c) throw new RemoteCallError(503, "unavailable");
    const g = safe(() => c.glauka?.() ?? null, null);
    if (!g) throw new RemoteCallError(503, "glauka-off");
    return g;
  };
  const windows = { brief: new KeyedWindows(BRIEF_PER_MIN, 60_000), ask: new KeyedWindows(GLAUKA_ASK_PER_MIN, 60_000),
    draft: new KeyedWindows(GLAUKA_DRAFT_PER_MIN, 60_000), send: new KeyedWindows(GLAUKA_SEND_PER_MIN, 60_000) };
  const take = (w: KeyedWindows, ctx: CallContext) => {
    const win = w.get(ctx.device.id);
    const wait = win.retryAfter(now());
    if (wait > 0) throw new RemoteCallError(429, "rate-limited", { retryAfterMs: wait });
    win.add(now());
  };
  const audit = (ctx: CallContext, kind: string, outcome: string, reason: string | null, len: number | null = null) =>
    o.audit?.write({ ts: now(), ev: "glauka", device: ctx.device.id, kind, outcome, reason, len });

  // ── rozmowa ──
  const asking = new Set<string>();
  o.gate.registerKind("glauka.ask", async (ctx) => {
    take(windows.ask, ctx);
    const b = ctx.body;
    if (typeof b.text !== "string") throw new RemoteCallError(400, "bad-text");
    const text = b.text.trim().replace(/\r\n?/g, "\n");
    if (!text || text.length > 4000 || !validCommanderPrompt(text)) throw new RemoteCallError(400, "bad-text");
    if (b.conversationId !== undefined && (typeof b.conversationId !== "string" || !CONVERSATION_RE.test(b.conversationId))) throw new RemoteCallError(400, "bad-request");
    const g = glauka();
    if (!g.ready()) throw new RemoteCallError(503, "glauka-off");
    if (asking.has(ctx.device.id)) throw new RemoteCallError(429, "busy", { retryAfterMs: 1000 });
    asking.add(ctx.device.id);
    const cid = typeof b.conversationId === "string" ? b.conversationId : "c_" + randomBytes(6).toString("hex");
    try {
      const plan = await g.plan(text, cid, ctx.signal);
      const v = plan.glauka;
      const reply = { conversationId: v?.conversationId ?? cid, lang: v?.lang ?? "en", say: maskLine(v?.say ?? plan.reply, 300),
        points: (v?.points ?? []).slice(0, 5).map((p) => maskLine(p, 160)).filter(Boolean), ...(v?.macOnly ? { macOnly: v.macOnly } : {}),
        ...(v?.draft || v?.heldPrompt ? { drafted: true } : {}) };
      audit(ctx, "ask", "ok", v?.macOnly ?? (v?.draft || v?.heldPrompt ? "draft" : null), text.length);
      o.poke();
      return { reply, draft: phoneDraftView(g.draft()) };
    } catch (e) {
      if (e instanceof RemoteCallError) throw e;
      const err = askError(e);
      audit(ctx, "ask", "error", err.code, text.length);
      throw err;
    } finally { asking.delete(ctx.device.id); }
  });

  // ── szkic ──
  o.gate.registerKind("glauka.draft", (ctx) => {
    take(windows.draft, ctx);
    return { draft: phoneDraftView(glauka().draft()) };
  });

  /** Szkic z żądania = dokładnie widoczny szkic w tej wersji i z tym odciskiem; sprawdzane synchronicznie. */
  const shown = (g: RemoteGlauka, b: Record<string, unknown>): Draft => {
    if (typeof b.draftId !== "string" || !DRAFT_ID_RE.test(b.draftId) || typeof b.rev !== "number" || !Number.isInteger(b.rev) || b.rev < 1 || b.rev > 99
      || typeof b.sig !== "string" || !SIG_RE.test(b.sig)) throw new RemoteCallError(400, "bad-request");
    const d = g.draft();
    if (!d || d.id !== b.draftId) throw new RemoteCallError(410, "draft-gone", { draft: phoneDraftView(d) });
    const v = phoneDraftView(d)!;
    if (d.rev !== b.rev || v.sig !== b.sig) throw new RemoteCallError(409, "draft-changed", { draft: v });
    return d;
  };

  o.gate.registerKind("glauka.send", async (ctx) => {
    take(windows.send, ctx);
    const g = glauka();
    let d: Draft;
    try { d = shown(g, ctx.body); } catch (e) { if (e instanceof RemoteCallError) audit(ctx, "send", "refused", e.code); throw e; }
    const v = phoneDraftView(d)!;
    if (v.masked) { audit(ctx, "send", "refused", "masked"); throw new RemoteCallError(409, "masked", { draft: v }); }
    // Znaki niewidoczne: telefon nie pokazuje tego, co dostałby agent — jak sekret, Send tylko na Macu.
    if (hasHiddenChars(d.prompt)) { audit(ctx, "send", "refused", "hidden-chars"); throw new RemoteCallError(409, "masked", { draft: v }); }
    // Zasięg (adresat pracuje, czeka, nie ma go albo szkic nie ma adresata) usługa sprawdza sama, nie tylko strona.
    if (!v.canSend) { audit(ctx, "send", "refused", "reach"); throw new RemoteCallError(409, "reach", { draft: v }); }
    // Ta sama trasa wysyłki co Send na Macu; numer wersji i odcisk sprawdza też szkic, zanim cokolwiek wyjdzie.
    const r = await g.send({ draftId: d.id, rev: d.rev, sig: v.sig });
    o.poke();
    const fresh = phoneDraftView(g.draft());
    if (r.status === 200 && r.body.outcome === "sent") {
      audit(ctx, "send", "sent", null, d.prompt.length);
      return { outcome: "sent", text: maskLine(r.body.text, 200) || "Sent.", draft: fresh };
    }
    if (r.status === 200) {
      audit(ctx, "send", "refused", typeof r.body.reason === "string" ? r.body.reason : "refused");
      return { outcome: "refused", text: maskLine(r.body.text, 200) || "Not sent.", draft: fresh };
    }
    const err = draftError(r);
    audit(ctx, "send", "refused", err.code);
    throw new RemoteCallError(err.status, err.code, { draft: fresh });
  });

  o.gate.registerKind("glauka.discard", async (ctx) => {
    take(windows.send, ctx);
    const g = glauka();
    let d: Draft;
    try { d = shown(g, ctx.body); } catch (e) { if (e instanceof RemoteCallError) audit(ctx, "discard", "refused", e.code); throw e; }
    const r = await g.discard(d.id);
    o.poke();
    const fresh = phoneDraftView(g.draft());
    if (r.status !== 200) { const err = draftError(r); audit(ctx, "discard", "refused", err.code); throw new RemoteCallError(err.status, err.code, { draft: fresh }); }
    audit(ctx, "discard", "ok", null);
    return { draft: fresh };
  });

  // ── brief ──
  let cached: { digest: string; brief: PhoneBrief } | null = null;
  let pending: { digest: string; p: Promise<PhoneBrief> } | null = null;
  let lastModelAt = -Infinity;
  let modelCalls = 0;
  const computeBrief = async (g: RemoteGlauka, c: RemoteCoreApi, since: number): Promise<PhoneBrief | null> => {
    const body = c.agents();
    const rows = body.agents.filter((a) => !a.closed && visibleRow(a)).slice(0, BRIEF_ROWS);
    const cards = await Promise.all(rows.map((a) => g.card(a.id).then(phoneCardView, () => null)));
    const items: BriefItem[] = rows.map((a, i) => { const s = slimRow(a, body.now, null, 0); return { id: a.id, name: s.name, group: s.group, line: s.line, card: cards[i] }; });
    const work = (await g.work().catch(() => [] as WorkEntry[])).filter((e) => e.ended > since).sort((a, b) => b.ended - a.ended).slice(0, BRIEF_WORK);
    if (!items.length && !work.length) return null;
    const digest = createHash("sha256").update(JSON.stringify([items.map((x) => [x.id, x.group, x.line, x.card?.at ?? 0, x.card?.state ?? ""]), work.map((e) => e.id)])).digest("hex");
    if (cached && cached.digest === digest) return cached.brief;
    if (pending && pending.digest === digest) return pending.p;
    const lang = safe(() => g.lang(), "en" as const);
    const run = async (): Promise<PhoneBrief> => {
      const at = now();
      let text: string | null = null;
      let skipped = false;
      if (at - lastModelAt >= BRIEF_MODEL_EVERY_MS && g.ready()) {
        const prev = lastModelAt;
        lastModelAt = at;
        modelCalls++;
        const tok = randomBytes(9).toString("hex");
        const fence = (x: unknown) => `<<<DATA-${tok}\n${JSON.stringify(x)}\nDATA-${tok}>>>`;
        const input = { since: hm(since), now: hm(at),
          agents: fence(items.map((x) => ({ name: x.name, state: x.group, line: x.line, ...(x.card ? { topic: x.card.topic, now: x.card.now, done: x.card.done, asks: x.card.asks } : {}) }))),
          work: fence(work.map((e) => ({ name: maskLine(e.agent, 60), project: maskLine(e.project, 60), outcome: e.outcome, title: maskLine(e.title, 120) }))) };
        // Bez sygnału klienta: brief z modelu kończy się także po zamknięciu strony (najwyżej raz na okno, limit czasu modelu).
        try { text = maskLine(await g.brief(input, lang), 400) || null; }
        catch (e) {
          // Glauka zajęta rozmową: model nie ruszył, więc okno zostaje otwarte, a brief z kart nie trafia do pamięci.
          if (e instanceof CommanderError && !(e instanceof CommanderLimitError) && e.status === 409) { lastModelAt = prev; skipped = true; }
          log("remote.brief", { outcome: e instanceof CommanderError ? String(e.status) : "error" });
          text = null;
        }
      }
      const brief: PhoneBrief = text ? { text, at, source: "glauka" } : { text: cardsBrief(items, work, lang), at, source: "cards" };
      if (!skipped) cached = { digest, brief };
      return brief;
    };
    const p = run();
    pending = { digest, p };
    try { return await p; } finally { if (pending?.p === p) pending = null; }
  };

  o.gate.registerKind("brief.get", async (ctx) => {
    take(windows.brief, ctx);
    const b = ctx.body;
    if (b.since !== undefined && (typeof b.since !== "number" || !Number.isFinite(b.since))) throw new RemoteCallError(400, "bad-request");
    const c = safe(() => o.core(), null);
    if (!c) throw new RemoteCallError(503, "unavailable");
    const g = glauka();
    const t = now();
    const since = Math.min(t, Math.max(t - BRIEF_SINCE_MAX_MS, typeof b.since === "number" ? b.since : t - BRIEF_SINCE_MAX_MS));
    const brief = await computeBrief(g, c, since);
    audit(ctx, "brief", "ok", brief?.source ?? "empty");
    return { brief };
  });

  return { close: () => { cached = null; pending = null; }, briefCalls: () => modelCalls };
}

function hm(t: number): string { const d = new Date(t); return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; }

/** Błędy planera Glauki → kody telefonu (bez treści). */
function askError(e: unknown): RemoteCallError {
  if (e instanceof CommanderLimitError) return new RemoteCallError(429, "calls-limit", e.until ? { retryAfterMs: Math.max(1000, e.until - Date.now()) } : {});
  if (e instanceof CommanderError) {
    if (e.status === 400) return new RemoteCallError(400, "bad-text");
    if (e.status === 409) return new RemoteCallError(409, "glauka-busy");
    if (e.status === 504) return new RemoteCallError(504, "model-timeout");
    if (e.status === 499) return new RemoteCallError(503, "unavailable");
    if (e.status === 503) return new RemoteCallError(503, e.reason === "no-claude" ? "glauka-off" : "glauka-error");
    return new RemoteCallError(502, "glauka-error");
  }
  return new RemoteCallError(502, "glauka-error");
}

/** Wynik trasy szkicu (kod z `GlaukaDraftError`) → kod telefonu. */
function draftError(r: { status: number; body: Record<string, unknown> }): { status: number; code: string } {
  const e = typeof r.body.error === "string" ? r.body.error : "";
  if (e === "rev") return { status: 409, code: "draft-changed" };
  if (e === "gone") return { status: 410, code: "draft-gone" };
  if (e === "busy") return { status: 409, code: "glauka-busy" };
  if (r.status === 501) return { status: 503, code: "glauka-off" };
  return { status: r.status >= 400 && r.status < 500 ? r.status : 503, code: "unavailable" };
}
