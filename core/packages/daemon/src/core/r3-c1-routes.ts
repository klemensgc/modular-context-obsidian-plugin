/** R3 C1 — trasy skupienia (od WP-FOLLOW-CUSTOMIZE `/api/focus-mode` to przestarzały alias `POST /api/follow {id: "tab:<tabId>"}`), końców workflowów i karty powrotu (kontrakt R3 §4.1).
 *
 *  Kolejność walidacji w każdej trasie: kształt ciała (400) → dostępność (501) → guard (403) → stan (404/409) →
 *  wykonanie. Odrzucona akcja niczego nie zmienia. Guard: /api/focus-mode i /api/workflow-ends/seen jak /api/pin
 *  (agent-caller = 403; nieustalony klient = 403 poza awarią lsof), /api/away/ack bez guardu (tylko stan widoku). */
import type { PeerInfo } from "./peer-guard";
import { FOCUS_TAB_ID_RE, FocusModeError, type FocusModeEntry } from "./focus-mode";
import { FollowError } from "./follow";
import { WF_ID_RE } from "./workflow-ends";
import { AWAY_ID_RE } from "./away";

export const R3_C1_ROUTES = ["/api/focus-mode", "/api/workflow-ends/seen", "/api/away/ack"] as const;
export const R3_C1_ROUTE_SET: ReadonlySet<string> = new Set<string>(R3_C1_ROUTES);

/** Haki DockServerHooks, których potrzebują trasy C1 (wszystkie opcjonalne: brak = 501). */
export interface R3C1RouteHooks {
  setFocusMode?(tabId: string, on: boolean, peer: PeerInfo | null): Promise<{ tabs: FocusModeEntry[]; replaced: string | null }>;
  markWorkflowSeen?(id: string, via: "open" | "ok"): { id: string; seenAt: number } | null;
  ackAway?(id: string): boolean;
}

type Reply = (status: number, body: unknown) => void;
type Guard = (route: "/api/focus-mode" | "/api/workflow-ends/seen") => Promise<boolean>;

export async function r3C1Route(path: string, o: Record<string, unknown>, hooks: R3C1RouteHooks, reply: Reply, guard: Guard,
  peer: () => PeerInfo | null): Promise<void> {
  if (path === "/api/focus-mode") {
    if (typeof o.tabId !== "string" || !FOCUS_TAB_ID_RE.test(o.tabId)) return reply(400, { ok: false, error: "bad tabId" });
    if (typeof o.on !== "boolean") return reply(400, { ok: false, error: "bad on" });
    if (!hooks.setFocusMode) return reply(501, { ok: false, error: "focus-mode unavailable" });
    if (!(await guard("/api/focus-mode"))) return;
    try {
      const r = await hooks.setFocusMode(o.tabId, o.on, peer());
      return reply(200, { ok: true, tabs: r.tabs, replaced: r.replaced });
    } catch (e) {
      if (e instanceof FocusModeError) return reply(e.status, { ok: false, error: e.code });
      // Alias Follow (WP-FOLLOW-CUSTOMIZE): limit 5 żywych pozycji zamiast zastępowania najstarszego taba.
      if (e instanceof FollowError) return reply(e.status, { ok: false, error: e.code });
      throw e;
    }
  }
  if (path === "/api/workflow-ends/seen") {
    if (typeof o.id !== "string" || !WF_ID_RE.test(o.id)) return reply(400, { ok: false, error: "bad id" });
    if (o.via !== "open" && o.via !== "ok") return reply(400, { ok: false, error: "bad via" });
    if (!hooks.markWorkflowSeen) return reply(501, { ok: false, error: "workflow-ends unavailable" });
    if (!(await guard("/api/workflow-ends/seen"))) return;
    const r = hooks.markWorkflowSeen(o.id, o.via);
    if (!r) return reply(404, { ok: false, error: "unknown" });
    return reply(200, { ok: true, id: r.id, seenAt: r.seenAt });
  }
  if (path === "/api/away/ack") {
    if (typeof o.id !== "string" || !AWAY_ID_RE.test(o.id)) return reply(400, { ok: false, error: "bad id" });
    if (!hooks.ackAway) return reply(501, { ok: false, error: "away unavailable" });
    if (!hooks.ackAway(o.id)) return reply(409, { ok: false, error: "changed" });
    return reply(200, { ok: true });
  }
  return reply(404, { ok: false, error: "not found" });
}
