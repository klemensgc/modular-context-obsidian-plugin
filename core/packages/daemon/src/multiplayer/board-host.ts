/** The flow host the service hands to MultiplayerFlow: it forwards to the board core's host once that exists and tells
 *  the flow since when the board serves, so that right after a restart an empty session list is not taken as every
 *  session gone. */
import type { FlowHost } from "./host";

export interface BoardHostDeps {
  /** The board core's host; null while the board core does not exist yet. */
  host: () => FlowHost | null;
  /** Since when the board serves (same clock as the flow); null = it does not serve yet. */
  servingSince: () => number | null;
  /** Codex binary for a new Codex task (from settings or the service's PATH, never from the request). */
  codexBin: () => Promise<string | null>;
  /** Pause before the next look for the board core when a turn-end listener is attached before it exists. */
  attachRetryMs?: number;
}

export function boardFlowHost(d: BoardHostDeps): FlowHost {
  const h = d.host;
  return {
    sessions: () => h()?.sessions() ?? [],
    // Until the board serves, the session list is empty only because nothing was read yet.
    readySince: () => d.servingSince(),
    send: (r) => h()?.send(r) ?? Promise.resolve({ outcome: "refused", reason: "disabled", requestId: "" }),
    confirmed: (rid, sid) => h()?.confirmed(rid, sid) ?? Promise.resolve(null),
    readTurn: (sid, m) => h()?.readTurn(sid, m) ?? Promise.resolve({ found: false, text: "" }),
    // Live view and Esc (Stop, and cancel of a prompt from another Mac of ours).
    readLive: (sid, m, cur) => h()?.readLive?.(sid, m, cur) ?? Promise.resolve({ found: false, records: [], cursor: 0 }),
    interrupt: (sid) => h()?.interrupt?.(sid) ?? Promise.resolve(false),
    projects: () => h()?.projects?.() ?? [],
    // Sources of a draft of an answer (none until the board core offers them: a draft then fails `runner-missing`).
    draft: () => h()?.draft?.() ?? null,
    // Etap 2: "Start an agent" starts a new session in a project of the board.
    spawn: (cwd) => h()?.spawn?.(cwd) ?? Promise.resolve(null),
    codexBin: d.codexBin,
    onTurnEnd: (cb) => {
      // The board core may not exist yet when the frame enables the feature: subscribe as soon as it does.
      let off: (() => void) | null = null;
      let stopped = false;
      const attach = () => {
        if (stopped) return;
        const cur = h();
        if (!cur) { const t = setTimeout(attach, d.attachRetryMs ?? 1000); t.unref?.(); return; }
        off = cur.onTurnEnd(cb);
      };
      attach();
      return () => { stopped = true; off?.(); };
    },
  };
}
