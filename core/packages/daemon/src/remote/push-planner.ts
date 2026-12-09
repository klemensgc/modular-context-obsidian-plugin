/** WP-REMOTE (plan §10, §8.2): planista powiadomień i rodzaje koperty `push.subscribe` / `push.unsubscribe` /
 *  `push.test`. Wszystko za wyłącznikiem `state.push.enabled` (domyślnie false, „experimental”).
 *
 *  Kiedy (tyk co 5 s na widoku slim, tylko gdy są subskrypcje):
 *  - agent w `needs` z `ask ∈ {question, permission, plan, codex, terminal}` → raz na `requestId` (albo wejście w stan);
 *  - agent śledzony (`followed`) w `done` → raz na koniec tury (`at`);
 *  - prośba od osoby (Multiplayer: pytanie do osoby albo prośba do agenta, `people.ts`) → najwyżej jedno na parę,
 *    dopóki coś od niej czeka nieobejrzane; para wraca do puli, gdy wszystko od niej jest obejrzane albo nic już nie
 *    czeka (wtedy zapomniane zdarzenie nie wychodzi nawet po progu bezczynności). Tytuł „<imię> asks your agent” /
 *    „<imię> asks you”, treść „Answer on your Mac”: bez tekstu prośby, loginu, projektu i liczby próśb. Każda wysyłka
 *    niesie listę par, od których coś jeszcze czeka (`open`), a strona i service worker zdejmują powiadomienia par
 *    spoza niej. Przy wyłączonym Multiplayerze albo przyjmowaniu źródło jest puste;
 *  - tylko gdy bezczynność właściciela na Macu ≥ 120 s albo nieznana; zdarzenie sprzed progu czeka i wychodzi po
 *    przekroczeniu progu, jeśli nadal jest w widoku;
 *  - nie do urządzenia, które odpytywało stan w ostatnich 30 s (ma stronę na wierzchu);
 *  - limity: 1 na agenta na 60 s, 30 na godzinę łącznie (zdarzenie ponad limit czeka, póki aktualne).
 *  Treść bez tekstu pytania (decyzja 6): `{v:1, agentId, kind, title, body}`; tytuł „<agent> needs you” /
 *  „<agent> finished”. Końcówka 404/410 → operacja `push.unsub`. */
import type { RemoteAuthority } from "./authority";
import { RemoteCallError, type RemoteGate } from "./gate";
import { SlidingWindow } from "./limits";
import { liveAsks, personName, readPeople, type PeopleAsk, type PeopleSource } from "./people";
import type { SlimAgent, SlimAsk } from "./slim";
import { b64urlBytes, type RemotePushSub, type RemoteState } from "./state-schema";
import { endpointAllowed, generateVapid, sendPush, type FetchLike, type SendResult, type VapidKeys } from "./webpush";

export const PLANNER_TICK_MS = 5_000;
export const IDLE_THRESHOLD_MS = 120_000;
export const RECENT_POLL_MS = 30_000;
export const PER_AGENT_MS = 60_000;
export const PER_HOUR = 30;

const ASKS: ReadonlySet<SlimAsk> = new Set(["question", "permission", "plan", "codex", "terminal"]);

export type PeerPushKind = "peer-question" | "peer-agent";
export type PushKind = SlimAsk | "done" | PeerPushKind;

/** `peer` (tylko prośby od osób): nieprzezroczysty identyfikator pary, znacznik powiadomienia na telefonie.
 *  `open`: pary, od których coś jeszcze czeka; telefon zdejmuje powiadomienia pozostałych par. */
export interface PushMessage { v: 1; agentId: string; kind: PushKind; title: string; body: string; peer?: string; open?: string[] }

export const PEER_BODY = "Answer on your Mac";

/** Treść powiadomienia — wyłącznie nazwa agenta i rodzaj zdarzenia, nigdy tekst pytania. */
export function pushMessage(agentId: string, agentName: string, kind: PushKind): PushMessage {
  const name = (agentName.replace(/[\u0000-\u001f\u007f-\u009f]+/g, " ").trim() || "Agent").slice(0, 40);
  if (kind === "done") return { v: 1, agentId, kind, title: `${name} finished`, body: "Open to see how it went." };
  if (kind === "peer-question" || kind === "peer-agent") return peerMessage("", agentName, kind);
  const body = kind === "permission" ? "A permission request is waiting." : kind === "plan" ? "A plan is ready on your Mac." : "A question is waiting.";
  return { v: 1, agentId, kind, title: `${name} needs you`, body };
}

/** Prośba od osoby: imię z tego Maca i rodzaj; nigdy tekst prośby, login, kod, projekt ani liczba próśb.
 *  Stuknięcie otwiera stronę telefonu, która mówi, że odpowiedź jest na Macu (z telefonu nie da się odpowiedzieć). */
export function peerMessage(peerId: string, name: string, kind: PeerPushKind): PushMessage {
  const n = personName(name);
  return { v: 1, agentId: "", kind, title: kind === "peer-agent" ? `${n} asks your agent` : `${n} asks you`, body: PEER_BODY, ...(peerId ? { peer: peerId } : {}) };
}

export interface PushStats { sent: number; failed: number; lastError: string | null }

export interface PushPlannerOptions {
  view(): { agents: SlimAgent[] } | null;
  /** Prośby od osób czekające na tym Macu (puste przy wyłączonym Multiplayerze albo przyjmowaniu). */
  people?: PeopleSource;
  idleMs(): number | null;
  state(): Readonly<RemoteState> | null;
  lastPollAt(deviceId: string): number | null;
  send(sub: RemotePushSub, payload: Buffer): Promise<SendResult>;
  unsub(deviceId: string): void;
  now?: () => number;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export class PushPlanner {
  private fired = new Set<string>();
  private readonly perAgent = new Map<string, number>();
  private readonly hourly = new SlidingWindow(PER_HOUR, 3600_000);
  private readonly now: () => number;
  readonly stats: PushStats = { sent: 0, failed: 0, lastError: null };
  private busy = false;

  constructor(private readonly o: PushPlannerOptions) { this.now = o.now ?? Date.now; }

  /** Jeden przebieg; wynik = liczba zdarzeń, dla których poszła co najmniej jedna wysyłka. */
  async tick(): Promise<number> {
    if (this.busy) return 0;
    const s = this.o.state();
    if (!s || !s.enabled || !s.push.enabled || !s.push.vapid || s.push.subs.length === 0) return 0;
    const view = this.o.view();
    if (!view) return 0;
    this.busy = true;
    try {
      const now = this.now();
      const cands: Array<{ key: string; limit: string; msg: () => PushMessage }> = [];
      // Najpierw osoby: ich prośba wygasa po 10 min, więc przy limicie godzinowym idą przed agentami.
      const waiting = liveAsks(readPeople(this.o.people), now);
      const open = openPeers(waiting);
      const firstUnseen = new Map<string, PeopleAsk>();
      for (const p of waiting) if (!p.seen && !firstUnseen.has(p.peerId)) firstUnseen.set(p.peerId, p);
      for (const [peerId, p] of firstUnseen) {
        cands.push({ key: `peer|${peerId}`, limit: `peer|${peerId}`, msg: () => ({ ...peerMessage(peerId, p.name, p.kind === "agent" ? "peer-agent" : "peer-question"), open }) });
      }
      for (const a of view.agents) {
        if (a.group === "needs" && a.ask && ASKS.has(a.ask)) { const k = a.ask; cands.push({ key: `${a.id}|n|${a.requestId ?? a.at ?? 0}`, limit: a.id, msg: () => withOpen(pushMessage(a.id, a.name, k), open) }); }
        else if (a.group === "done" && a.followed) cands.push({ key: `${a.id}|d|${a.at ?? 0}`, limit: a.id, msg: () => withOpen(pushMessage(a.id, a.name, "done"), open) });
      }
      // Zapominamy zdarzenia, których już nie ma w widoku (rozstrzygnięte nigdy nie wyjdą).
      const live = new Set(cands.map((c) => c.key));
      for (const k of this.fired) if (!live.has(k)) this.fired.delete(k);
      const idle = this.o.idleMs();
      if (idle !== null && idle < IDLE_THRESHOLD_MS) return 0;
      let count = 0;
      for (const c of cands) {
        if (this.fired.has(c.key)) continue;
        const last = this.perAgent.get(c.limit);
        if (last !== undefined && now - last < PER_AGENT_MS) continue;
        if (this.hourly.retryAfter(now) > 0) continue;
        // Odbiorców liczy świeży stan, nie ten sprzed pierwszej dostawy: odwołanie albo wylogowanie w trakcie serii
        // zatrzymuje kolejne wysyłki do tego telefonu.
        const targets = this.recipients().filter((x) => {
          const p = this.o.lastPollAt(x.deviceId);
          return p === null || now - p >= RECENT_POLL_MS;
        });
        this.fired.add(c.key);
        if (!targets.length) continue; // każde urządzenie ma stronę na wierzchu — widzi to samo
        this.perAgent.set(c.limit, now);
        this.hourly.add(now);
        const payload = Buffer.from(JSON.stringify(c.msg()), "utf8");
        let any = false;
        for (const t of targets) {
          if (!this.recipients().some((x) => x.deviceId === t.deviceId && x.endpoint === t.endpoint)) continue;
          any = (await this.deliver(t, payload)) || any;
        }
        if (any) count++;
      }
      return count;
    } finally { this.busy = false; }
  }

  /** Subskrypcje, które w tej chwili mogą dostać powiadomienie: dostęp i powiadomienia włączone, urządzenie
   *  nieodwołane, subskrypcja nadal w stanie (wylogowanie ją zdejmuje). */
  private recipients(): RemotePushSub[] {
    const s = this.o.state();
    if (!s || !s.enabled || !s.push.enabled || !s.push.vapid) return [];
    const active = new Set(s.devices.filter((d) => d.revokedAt === null).map((d) => d.id));
    return s.push.subs.filter((x) => active.has(x.deviceId));
  }

  /** Wysyłka do jednej subskrypcji z obsługą 404/410 i statystyką (bez adresu końcówki w logu). */
  async deliver(sub: RemotePushSub, payload: Buffer): Promise<boolean> {
    const r = await this.o.send(sub, payload);
    if (r.ok) { this.stats.sent++; this.o.log?.("remote.push.sent", { status: r.status }); return true; }
    this.stats.failed++;
    this.stats.lastError = r.gone ? "gone" : r.error;
    this.o.log?.("remote.push.failed", { status: r.status, why: r.error });
    if (r.gone) this.o.unsub(sub.deviceId);
    return false;
  }

  reset(): void { this.fired.clear(); this.perAgent.clear(); this.hourly.clear(); }
}

/** Lista par z czekającymi prośbami tylko wtedy, gdy jakaś jest (stary kształt powiadomienia agenta bez zmian). */
function withOpen(m: PushMessage, open: string[]): PushMessage { return open.length ? { ...m, open } : m; }

/** Najwięcej par w polu `open` (ładunek Web Push ma najwyżej 4 KB). */
export const OPEN_MAX = 32;

/** Pary, od których coś czeka (bez powtórzeń, od najdłużej czekającej, najwyżej `OPEN_MAX`). */
function openPeers(waiting: readonly PeopleAsk[]): string[] { return [...new Set(waiting.map((p) => p.peerId))].slice(0, OPEN_MAX); }

// ── Spięcie z furtką ──

export interface InstallPushOptions {
  gate: RemoteGate;
  authority: RemoteAuthority;
  view(): { agents: SlimAgent[] } | null;
  people?: PeopleSource;
  idleMs(): number | null;
  now?: () => number;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
  fetch?: FetchLike;
  tickMs?: number;
}

export interface PushApi { planner: PushPlanner; close(): void }

export function installPush(o: InstallPushOptions): PushApi {
  const now = o.now ?? Date.now;
  const send = (sub: RemotePushSub, payload: Buffer): Promise<SendResult> => {
    const s = o.authority.state;
    if (!s || !s.origin || !s.push.vapid) return Promise.resolve({ ok: false, status: null, error: "bad-endpoint", gone: false });
    return sendPush(sub, payload, { vapid: s.push.vapid as VapidKeys, origin: s.origin, now: now(), fetch: o.fetch });
  };
  const planner = new PushPlanner({
    view: o.view, people: o.people, idleMs: o.idleMs, state: () => o.authority.state, lastPollAt: (id) => o.gate.lastPollAt(id),
    send, unsub: (deviceId) => { o.authority.addOp({ op: "push.unsub", deviceId }); }, now, log: o.log,
  });
  o.gate.pushStatus = () => ({ ...planner.stats });

  const on = () => { const s = o.authority.state; return !!s && s.enabled && s.push.enabled; };
  const off = () => new RemoteCallError(403, "push-off");

  o.gate.registerKind("push.subscribe", (ctx) => {
    if (!on()) throw off();
    const b = ctx.body;
    const keys = b.keys && typeof b.keys === "object" && !Array.isArray(b.keys) ? b.keys as Record<string, unknown> : null;
    if (!endpointAllowed(b.endpoint, ctx.state.origin)) throw new RemoteCallError(400, "bad-endpoint");
    if (!keys) throw new RemoteCallError(400, "bad-request");
    const p = b64urlBytes(keys.p256dh, 65), a = b64urlBytes(keys.auth, 16);
    if (!p || p[0] !== 4 || !a) throw new RemoteCallError(400, "bad-request");
    o.authority.addOp({ op: "push.sub", sub: { deviceId: ctx.device.id, endpoint: b.endpoint as string, p256dh: keys.p256dh as string, auth: keys.auth as string, createdAt: ctx.now } });
    o.log?.("remote.push.subscribed");
    return { subscribed: true };
  });

  o.gate.registerKind("push.unsubscribe", (ctx) => {
    if (o.authority.state?.push.subs.some((x) => x.deviceId === ctx.device.id)) o.authority.addOp({ op: "push.unsub", deviceId: ctx.device.id });
    return {};
  });

  o.gate.registerKind("push.test", async (ctx) => {
    if (!on()) throw off();
    const s = o.authority.state!;
    const sub = s.push.subs.find((x) => x.deviceId === ctx.device.id);
    if (!sub || !s.push.vapid) throw new RemoteCallError(409, "no-subscription");
    const msg: PushMessage = withOpen({ v: 1, agentId: "", kind: "done", title: "modularOS", body: "Test notification from your Mac." }, openPeers(liveAsks(readPeople(o.people), now())));
    const r = await send(sub, Buffer.from(JSON.stringify(msg), "utf8"));
    if (r.ok) { planner.stats.sent++; return { sent: true }; }
    planner.stats.failed++;
    planner.stats.lastError = r.gone ? "gone" : r.error;
    if (r.gone) o.authority.addOp({ op: "push.unsub", deviceId: ctx.device.id });
    throw new RemoteCallError(502, "push-failed", { status: r.status });
  });

  // Para VAPID przy pierwszym włączeniu powiadomień (operacja `push.vapid`, aplikacja zapisuje ją w rekordzie).
  const ensureVapid = () => {
    const s = o.authority.state;
    if (s && s.enabled && s.push.enabled && !s.push.vapid) {
      o.authority.addOp({ op: "push.vapid", vapid: generateVapid() });
      o.log?.("remote.push.vapid");
    }
  };
  const offAuth = o.authority.onChange(ensureVapid);
  const offClose = o.gate.onClose(() => planner.reset());
  ensureVapid();
  const timer = setInterval(() => { void planner.tick().catch(() => undefined); }, o.tickMs ?? PLANNER_TICK_MS);
  timer.unref?.();

  return { planner, close: () => { clearInterval(timer); offAuth(); offClose(); } };
}
