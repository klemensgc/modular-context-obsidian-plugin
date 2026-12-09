/** WP-FOLLOW-CUSTOMIZE §6.2: trasy jednego zbioru „śledzonych” i skoku do grupy.
 *
 *  Kolejność walidacji jak w trasach R3: kształt ciała (400) → dostępność (501) → guard (403) → stan (404/409) →
 *  wykonanie. Odrzucona akcja niczego nie zmienia. Guard `/api/follow` i `/api/follow/clear` jak `/api/pin` (agent-caller =
 *  403; nieustalony klient = 403 poza awarią lsof); `/api/focus-group` bez guardu (jak `/api/focus-tab`: tylko istniejący
 *  terminal, bez nowych okien).
 *  - `POST /api/follow { id, on }` → `{ ok, key, on, items: [{key, at}] }` (żywe pozycje po zmianie); `id` = id wiersza
 *    (`p:…`, `c:…`), `agent:<sid>`, `tab:<tabId>` albo `proj:<projectId>`. 400 `bad id` | `bad on`; 404 `unknown`;
 *    409 `limit` | `no-session` | `empty` | `not-followable` (`rest`, `proj:other`).
 *  - `POST /api/follow/clear {}` → `{ ok, cleared }` (ile żywych pozycji zdjęto).
 *  - `POST /api/focus-group { id }` → `{ ok, result, id, app?, reason }`; 400 `bad id`; 404 `unknown-group`. */
import type { PeerInfo } from "./peer-guard";
import { FollowError, parseFollowTarget, type FollowEntry } from "./follow";

export const FOLLOW_ROUTES = ["/api/follow", "/api/follow/clear", "/api/focus-group"] as const;
export type FollowRoute = typeof FOLLOW_ROUTES[number];
export const FOLLOW_ROUTE_SET: ReadonlySet<string> = new Set<string>(FOLLOW_ROUTES);

export interface FollowGroupJump { result: string; id: string | null; app: string | null; reason: string | null }

/** Haki DockServerHooks tras follow (brak = 501). */
export interface FollowRouteHooks {
  setFollow?(id: string, on: boolean, peer: PeerInfo | null): Promise<{ key: string; on: boolean; items: FollowEntry[] }>;
  clearFollow?(peer: PeerInfo | null): Promise<{ cleared: number }>;
  /** null = nieznana grupa (404 `unknown-group`). */
  focusGroup?(id: string): Promise<FollowGroupJump | null>;
}

type Reply = (status: number, body: unknown) => void;
type Guard = (route: "/api/follow" | "/api/follow/clear") => Promise<boolean>;
/** Id kropki; `p:<widok>:<terminal>` = kropka karty wtyczki bez sesji (`groups.ts`, tryb kart). */
const GROUP_ID_RE = /^(?:agent:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}|tab:(?:main|t_[0-9a-z]{8})(?:@\d{1,4})?|proj:(?:[pg]_[0-9a-f]{8}|other)|rest|p:\d{1,4}:\d{1,7})$/;

export async function followRoute(path: string, o: Record<string, unknown>, hooks: FollowRouteHooks, reply: Reply, guard: Guard,
  peer: () => PeerInfo | null): Promise<void> {
  try {
    if (path === "/api/follow") {
      const target = parseFollowTarget(o.id);
      if (!target) return reply(400, { ok: false, error: "bad id" });
      if (typeof o.on !== "boolean") return reply(400, { ok: false, error: "bad on" });
      if (!hooks.setFollow) return reply(501, { ok: false, error: "follow unavailable" });
      if (!(await guard("/api/follow"))) return;
      if (target.kind === "not-followable") return reply(409, { ok: false, error: "not-followable" });
      const r = await hooks.setFollow(o.id as string, o.on, peer());
      return reply(200, { ok: true, key: r.key, on: r.on, items: r.items });
    }
    if (path === "/api/follow/clear") {
      if (!hooks.clearFollow) return reply(501, { ok: false, error: "follow unavailable" });
      if (!(await guard("/api/follow/clear"))) return;
      const r = await hooks.clearFollow(peer());
      return reply(200, { ok: true, cleared: r.cleared });
    }
    if (path === "/api/focus-group") {
      if (typeof o.id !== "string" || !GROUP_ID_RE.test(o.id)) return reply(400, { ok: false, error: "bad id" });
      if (!hooks.focusGroup) return reply(501, { ok: false, error: "groups unavailable" });
      const r = await hooks.focusGroup(o.id);
      if (!r) return reply(404, { ok: false, error: "unknown-group" });
      return reply(r.result === "gone" ? 404 : 200, { ok: r.result !== "gone", result: r.result, id: r.id,
        ...(r.app ? { app: r.app } : {}), reason: r.reason });
    }
  } catch (e) {
    if (e instanceof FollowError) return reply(e.status, { ok: false, error: e.code });
    throw e;
  }
  return reply(404, { ok: false, error: "not found" });
}
