/** Sprzątanie listy (16.11, `tidy.ts`): gesty ręczne `POST /api/dismiss` i `POST /api/tidy`.
 *
 *  Kolejność walidacji jak w trasach R3: kształt ciała (400) → dostępność (501) → guard (403) → stan (404/409) →
 *  wykonanie. Guard jak `/api/pin` (agent-caller = 403; nieustalony klient = 403 poza awarią lsof): agent nie chowa
 *  sobie wierszy z listy właściciela. Schowanie niczego nie kasuje — sesja wraca sama przy nowej aktywności.
 *  - `POST /api/dismiss { id }` → `{ ok, id, sessionId }`; 400 `bad id`; 404 `unknown` (brak wiersza na liście);
 *    409 `pinned` | `working` | `no-session`.
 *  - `POST /api/tidy { scope: "finished", projectId? }` → `{ ok, hidden, ids, workflows }` (ile wierszy schowano, które, ile
 *    zakończonych sukcesem workflowów zamknięto); 400 `bad scope` | `bad projectId`; z `projectId` (WP-FOLLOW-CUSTOMIZE §4,
 *    filtr widgetu) tylko wiersze i workflowy tego projektu (`other` = bez projektu), 404 `unknown-project`. */
import type { PeerInfo } from "./peer-guard";
import { TidyError } from "./tidy";

export const TIDY_ROUTES = ["/api/dismiss", "/api/tidy"] as const;
export type TidyRoute = typeof TIDY_ROUTES[number];
export const TIDY_ROUTE_SET: ReadonlySet<string> = new Set<string>(TIDY_ROUTES);

/** Haki DockServerHooks tras sprzątania (brak = 501). */
export interface TidyRouteHooks {
  dismissAgent?(id: string, peer: PeerInfo | null): Promise<{ id: string; sessionId: string }>;
  tidyAgents?(scope: "finished", peer: PeerInfo | null, projectId?: string | null): Promise<{ hidden: number; ids: string[]; workflows: number }>;
}

type Reply = (status: number, body: unknown) => void;
type Guard = (route: TidyRoute) => Promise<boolean>;
const ROW_ID_RE = /^(?:p:\d{1,4}:\d{1,6}|c:[A-Za-z0-9_-]{8,128})$/;
/** Projekt filtra widgetu: `p_…`/`g_…` albo `other` (wiersze bez projektu). */
export const PROJECT_FILTER_RE = /^(?:[pg]_[0-9a-f]{8}|other)$/;

export async function tidyRoute(path: string, o: Record<string, unknown>, hooks: TidyRouteHooks, reply: Reply, guard: Guard,
  peer: () => PeerInfo | null): Promise<void> {
  try {
    if (path === "/api/dismiss") {
      if (typeof o.id !== "string" || !ROW_ID_RE.test(o.id)) return reply(400, { ok: false, error: "bad id" });
      if (!hooks.dismissAgent) return reply(501, { ok: false, error: "dismiss unavailable" });
      if (!(await guard("/api/dismiss"))) return;
      const r = await hooks.dismissAgent(o.id, peer());
      return reply(200, { ok: true, id: r.id, sessionId: r.sessionId });
    }
    if (path === "/api/tidy") {
      if (o.scope !== "finished") return reply(400, { ok: false, error: "bad scope" });
      if (o.projectId !== undefined && o.projectId !== null && (typeof o.projectId !== "string" || !PROJECT_FILTER_RE.test(o.projectId))) {
        return reply(400, { ok: false, error: "bad projectId" });
      }
      if (!hooks.tidyAgents) return reply(501, { ok: false, error: "tidy unavailable" });
      if (!(await guard("/api/tidy"))) return;
      const r = await hooks.tidyAgents("finished", peer(), typeof o.projectId === "string" ? o.projectId : null);
      return reply(200, { ok: true, hidden: r.hidden, ids: r.ids, workflows: r.workflows });
    }
  } catch (e) {
    if (e instanceof TidyError) return reply(e.status, { ok: false, error: e.code });
    throw e;
  }
  return reply(404, { ok: false, error: "not found" });
}
